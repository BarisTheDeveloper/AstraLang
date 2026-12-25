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
global sm_find_struct
global sm_lookup_fn
global sm_lookup_local
global sm_lookup_global
global type_name
global types_assignable
global tail_unknown_type

%define MAX_CALL_NEST 64
%define FN_SIZE     (72 + 4 * MAX_PARAMS)
%define GLOB_SIZE   48
%define LOC_SIZE    48

%define MAX_STRUCT  1024
%define MAX_FIELDS  8192
%define IF_CASE     1           ; N_IF.NA_D: made of a case, its condition has been checked
%define IF_LAST     2           ; and no value is left for an else
%define IF_WRONG    4           ; its condition was reported, do not look again
%define FLD_SIZE    32
%define ST_SIZE     64
%define ST_ENUM     32
%define ST_TEXT     40

%define L_NAME      0
%define L_NLEN      8
%define L_TYPE      16
%define L_SLOT      20
%define L_FLAGS     24
%define L_ADDR       28           ; the address of this local is taken somewhere
%define L_NODE      32
%define L_USED      40
%define L_VID       44

%define G_NAME      0
%define G_NLEN      8
%define G_TYPE      16
%define G_FLAGS     20
%define G_NODE      24
%define G_USED      32

; what `+` with text on one side calls, in the order of tf_names
%define TF_JOIN     0    ; (a, b) -> a + b
%define TF_APPEND   1    ; (b, a) -> a + b
%define TF_SPACED   2    ; (a, b) -> a, a space, b
%define TF_INT      3    ; a value -> its text
%define TF_FLOAT    4
%define TF_BOOL     5
%define TF_CHAR     6
%define TF_LEN      7    ; text -> its length
%define TF_AT       8    ; (text, i) -> Char
%define TF_APPEND_TO 9   ; (b, p) -> *p = *p + b
%define TF_COUNT    10
%define F_NAME      0
%define F_NLEN      8
%define F_NODE      16
%define F_RET       24
%define F_NPARAM    28
%define F_PTYPES    64  ; MAX_PARAMS dwords
%define F_FLAGS     48
%define F_SUM       56   ; summary: bits 0-3 param i reaches a global, bit 4+i two params of group i linked, bit 8+4i+j param i stored through param j, bit 24+ pair linked. Param i and i+4 are one group and share their bits
%define F_SUM2      52   ; bits 0-3 param i may flow into the result, bit 4 result may be OUT/GLB, bit 8+j a global-derived value may be stored through param j, bit 12+i it was read through param i, bit 16+i it leads to the value of param i
%define F_SUM3      (64 + 4 * MAX_PARAMS) ; what was read through param i: bit 4i+j stored through param j, bit 16+i reaches a global
%define F_NVAR      60   ; variable ids used in the body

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
sm_nstr:     dd 0                 ; string literals seen by sm_depth_walk
sm_maxlocal: dq 0
sm_maxslot: dq 0
sm_nvar:    dd 0
sm_kept:    dd 0         ; a scope under check keeps its slots (address taken)
sm_fields_full: dd 0
tn_len:     dd 0
sm_paramcount: dd 0
sm_structs:  dq 0
sm_nstruct:  dq 0
sm_fields:   dq 0
sm_nfield:   dq 0
sm_n2s:      dq 0
sm_nnameid:  dq 0

section .bss
sm_calldepth: resq 1
sm_mtok:      resq 1                  ; see sm_method_fn
sm_prog:    resq 1                      ; the N_PROGRAM
at_len:      resq 1                     ; the name of `len` of the struct a `for each` is over
each_count:  resd 1
             resd 1
each_first:  resq 1                     ; the declarations in front of a `for each`
each_last:   resq 1
sm_enums:    resd 1                     ; is there an enum?
sm_incase:   resd 1                     ; in a case, and in no loop inside it
case_n:      resq 1
case_seen:   resq 1024                  ; the values of the switch being checked
sm_text_fns: resq 2*TF_COUNT            ; sm_text_fn: function entry, name node; 0 = not needed so far
sm_locals:  resb LOC_SIZE*MAX_VARS          ; one entry per live variable
sm_vnode:   resq MAX_VARS                   ; every variable of the function, by vid
sm_vused:   resb MAX_VARS                   ; was it read, by vid (slots are reused)
sm_taint:   resd MAX_VARS                   ; mark bits per vid: TM_*
sm_each_of: resq MAX_VARS                   ; a variable of a `for each` -> the `&place` it was made of, or 0
sm_taint_changed: resd 1
sm_alias:       resw MAX_VARS            ; union-find parent per vid
sm_alias_cls:   resd MAX_VARS            ; marks owed to a whole class (by root)
sm_alias_glb:   resd 1                   ; sm_alias_roots met a global
sm_sum_changed:   resd 1
sm_cur_nvar:      resd 1
sm_curF:          resq 1
sm_taint_report:  resd 1
sm_ret_has_ptr:   resd 1
%define TN_CAP 200
tn_buf:     resb TN_CAP + 8

section .rdata
tn_int:     db "Int", 0
tn_float:   db "Float", 0
tn_bool:    db "Bool", 0
tn_string:  db "String", 0
tn_char:    db "Char", 0
tn_void:    db "Void", 0
tn_any:     db "AnyType", 0
tn_err:     db "error", 0
tn_null:    db "null", 0
tn_ptr:     db "Ptr[", 0
tn_lbr:     db "[", 0
tn_rbr:     db "]", 0
tn_unknown: db "unknown", 0

tx_expected:    db " expected ", 0
tx_found:       db ", found ", 0
tx_operator:    db "operator ", 0
tx_op_undef:    db " is not defined for ", 0
tx_op_undef2:   db "this operator is not defined for ", 0
os_p:   db "+", 0
os_m:   db "-", 0
os_s:   db "*", 0
os_d:   db "/", 0
os_r:   db "%", 0
os_eq:  db "==", 0
os_ne:  db "!=", 0
os_seq: db "===", 0
os_sne: db "!==", 0
os_gt:  db ">", 0
os_lt:  db "<", 0
os_ge:  db ">=", 0
os_le:  db "<=", 0
os_aa:  db "&&", 0
os_oo:  db "||", 0
os_inc: db "++", 0
os_dec: db "--", 0
os_bang: db "!", 0
os_amp: db "&", 0
os_pipe: db "|", 0
os_car: db "^", 0
os_til: db "~", 0
os_shl: db "<<", 0
os_shr: db ">>", 0
align 8
os_tab:
        dd TT_PLUS, 0
        dq os_p
        dd TT_MINUS, 0
        dq os_m
        dd TT_STAR, 0
        dq os_s
        dd TT_SLASH, 0
        dq os_d
        dd TT_PERCENT, 0
        dq os_r
        dd TT_EQ, 0
        dq os_eq
        dd TT_NE, 0
        dq os_ne
        dd TT_SEQ, 0
        dq os_seq
        dd TT_SNE, 0
        dq os_sne
        dd TT_GT, 0
        dq os_gt
        dd TT_LT, 0
        dq os_lt
        dd TT_GE, 0
        dq os_ge
        dd TT_LE, 0
        dq os_le
        dd TT_ANDAND, 0
        dq os_aa
        dd TT_OROR, 0
        dq os_oo
        dd TT_PLUSPLUS, 0
        dq os_inc
        dd TT_MINUSMINUS, 0
        dq os_dec
        dd TT_BANG, 0
        dq os_bang
        dd TT_AMP, 0
        dq os_amp
        dd TT_PIPE, 0
        dq os_pipe
        dd TT_CARET, 0
        dq os_car
        dd TT_TILDE, 0
        dq os_til
        dd TT_SHL, 0
        dq os_shl
        dd TT_SHR, 0
        dq os_shr
        dd 0, 0
        dq 0
tx_unknown_pre: db "unknown type name '", 0
tx_quote:       db "'", 0

t_undef: db "not found in this scope", 0
t_unused:       db "prefix the name with '_' if it is intentional", 0
t_noreturn:     db "a path reaches the end without a return and gives back zero", 0
t_toomany: db "a function has at most 16 parameters", 0
t_anytype: db "AnyType needs runtime type info (planned: stage 3)", 0
t_assign_const: db "constants cannot be reassigned", 0
t_redecl: db "a variable with this name already exists in this scope", 0
t_member: db "field and method access needs classes/structs (planned: stage 4)", 0
t_argcount: db "argument count does not match the declaration", 0
t_call_deep:  db "calls are nested more than 64 deep", 0
t_ret: db "returned value does not match the declared return type", 0
t_cond:         db "conditions must be Bool", 0
t_nomain:       db "every program needs 'process main()'", 0
t_main_params:  db "'main' takes no parameters", 0
t_void_value:   db "Void is not a value type", 0
t_break_out:    db "move it inside a while or for loop", 0
t_many_structs: db "more than 1024 structs and enums", 0
t_many_fields:  db "more than 8192 struct fields and enum values in total", 0
t_type_big:     db "a type cannot be larger than 16 MiB", 0
t_table_full:   db "too many distinct types (the type table holds 4096)", 0
t_body_decl:    db "a declaration needs a { } block here", 0
t_at:           db "at"
t_len:          db "len"
t_each_of:      db "for each needs an array or a String", 0
t_not_callable: db "only a function name or io.print can be called", 0
t_not_lvalue:   db "this expression cannot be assigned", 0
t_bad_pointee:  db "a pointer cannot point to Void or AnyType", 0
t_many_fns:     db "more than 8192 functions", 0
; no name in a source has an @; what is emitted ends before it
tfn_join:        db "__concat@0"
tfn_append:      db "__append@0"
tfn_spaced:      db "__spaced@0"
tfn_int:         db "__text_int@0"
tfn_float:       db "__fmt_float@0"
tfn_bool:        db "__text_bool@0"
tfn_char:        db "__text_char@0"
tfn_len:         db "__len@0"
tfn_at:          db "__at@0"
tfn_append_to:   db "__append_to@0"
tfn_end:
align 8
tf_names:       dq tfn_join, tfn_append, tfn_spaced, tfn_int, tfn_float, tfn_bool, tfn_char, tfn_len, tfn_at, tfn_append_to, tfn_end
tf_types:       dd TY_STRING, TY_STRING, TY_STRING, TY_INT, TY_FLOAT, TY_BOOL, TY_CHAR, TY_STRING, TY_STRING, TY_STRING
tf_second:      dd TY_STRING, TY_STRING, TY_STRING, 0, 0, 0, 0, 0, TY_INT, -1   ; 0: there is none, -1: Ptr[String]
tf_rets:        dd TY_STRING, TY_STRING, TY_STRING, TY_STRING, TY_STRING, TY_STRING, TY_STRING, TY_INT, TY_CHAR, TY_STRING
t_many_globals: db "more than 1024 globals", 0
t_addr_place:   db "only a variable, field, element or *p has an address", 0
t_addr_const:   db "there is no pointer to a constant", 0
sm_pairs:       db 3, 5, 9, 6, 10, 12   ; parameter pairs, as bit sets
t_esc_ret:      db "the address of a local would outlive it: it is returned", 0
t_esc_glob:     db "the address of a local would outlive it: it is stored in a global", 0
t_esc_thru:     db "the address of a local would outlive it: it is stored through a pointer into outside memory", 0
t_esc_callee_g: db "the address of a local would outlive it: the callee stores it in a global", 0
t_esc_callee_t: db "the address of a local would outlive it: the callee stores it through a pointer", 0
t_null_use:     db "null is only usable where a pointer is expected", 0
t_ptr_op:       db "pointers support only == and !=; there is no pointer arithmetic", 0
t_ptr_index:    db "a pointer cannot be indexed; use *p", 0
t_is_method:    db "this is a method: it needs '()' behind it", 0
t_no_types: db "this needs its types in brackets", 0
t_no_methods:   db "only a struct has methods", 0
t_no_method:    db "this struct has no method with that name", 0
t_with_self:    db "a method with 'self' is called on a value, not on the struct", 0
t_no_self:      db "a method without 'self' is called on the struct, not on a value", 0
t_self_const:   db "a method may change its struct, so it needs a variable", 0
t_delete:       db "only a Ptr[T] or null can be deleted", 0
t_deref:        db "only a Ptr[T] can be dereferenced", 0
t_frame:        db "this function needs more than 32 MiB of locals", 0
t_too_deep:    db "expression or statement tree is too deep (limit: 1000 levels, e.g. a chain of about 1000 operators)", 0
t_many_strs:   db "too many string literals (limit: 16384 in one program)", 0
t_nvars:        db "this function declares too many variables", 0
t_dup_struct:   db "a struct with this name already exists", 0
t_dup_field:    db "a field with this name already exists", 0
t_dup_type:     db "a type with this name already exists", 0
t_dup_value:    db "this enum has a value with that name or number already", 0
t_only_enum:    db "only an enum has values", 0
t_struct_value: db "only an enum has values, and this is a struct", 0
t_no_value:     db "this enum has no such value", 0
t_type_names:   db "more than 1024 distinct type names", 0
t_empty_text:   db 0
t_switch_of:    db "a switch needs an Int, a Char, a String or a value of an enum", 0
t_case_const:   db "a case needs a literal, a constant or a value of an enum", 0
t_case_twice:   db "there is a case for this value already", 0
t_case_break:   db "a case ends by itself, and break cannot leave the loop around a switch", 0
t_case_missing: db "there is no case for ", 0
t_comma:        db ", ", 0
t_dots:         db "...", 0
t_rec_struct:   db "this struct would contain itself", 0
t_unknown_type: db "unknown type name", 0
t_no_field:     db "this struct has no such field", 0
t_not_struct:   db "field access needs a struct value", 0
t_main_ret:     db "'main' cannot return a struct or array", 0
t_agg_temp:     db "a struct or array value must be read from a variable or field", 0
t_op_type:      db "this operator is not defined for this type", 0
t_glob_lit:     db "a global initialiser must be a literal", 0
t_glob_struct:  db "global struct initialisers are not supported yet", 0
t_many_values:  db "more than 65536 values in a list", 0
t_arr_init:     db "an array can only be initialised from a function call or a list of values", 0
t_arr_assign:   db "a whole array can only be assigned from a function call or a list of values", 0
t_not_array:    db "indexing needs an array", 0
t_index_type:   db "the index must be an Int", 0
t_index_range:  db "index out of bounds", 0
t_shift_range:  db "shift counts must be between 0 and 63", 0
t_agg_print:    db "this value cannot be printed", 0

extern ps_names
extern ps_name_id
extern mod_enum
extern mod_type
extern mod_private
extern mod_own_name
global sm_has_method
extern mod_span
extern mod_bind
extern mod_bad_name
extern mod_plain
extern mod_typed
extern dg_ctx
extern dg_inst
extern dg_base
extern dg_inst
extern mod_put_type
extern mod_exposed
%if FN_SIZE != MOD_FN_SIZE || GLOB_SIZE != MOD_GLOB_SIZE || F_NODE != MOD_FN_NODE || F_NPARAM != MOD_FN_NPARAM || G_NODE != MOD_GLOB_NODE
%error "module.asm reads these tables"
%endif
global sm_globals
global sm_nglobal
global sm_struct_at
global err_node
extern ps_nnames

section .text

; ---------------------------------------------------------------------------
; type_name(eax = type) -> rax = ptr, rdx = length
;   The text lives in one shared buffer: consume it before the next call.
; ---------------------------------------------------------------------------
type_name:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     dword [tn_len], 0
        mov     ecx, eax
        call    tn_render
        lea     rax, [rel tn_buf]
        mov     edx, [tn_len]
        mov     byte [rax+rdx], 0
        leave
        ret

; tn_put(rcx = ptr, rdx = len) -- append, truncating at TN_CAP
tn_put:
        mov     r8d, [tn_len]
        lea     r9, [rel tn_buf]
.l:
        test    rdx, rdx
        jz      .done
        cmp     r8d, TN_CAP
        jae     .done
        mov     al, [rcx]
        mov     [r9+r8], al
        inc     rcx
        inc     r8d
        dec     rdx
        jmp     .l
.done:
        mov     [tn_len], r8d
        ret

; tn_puts(rcx = NUL-terminated)
tn_puts:
        xor     edx, edx
.l:
        cmp     byte [rcx+rdx], 0
        je      tn_put
        inc     rdx
        jmp     .l

; tn_putn(ecx = non-negative number)
tn_putn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     eax, ecx
        lea     r8, [rbp-1]
        mov     ecx, 10
.l:
        xor     edx, edx
        div     ecx
        add     dl, '0'
        mov     [r8], dl
        dec     r8
        test    eax, eax
        jnz     .l
        lea     rcx, [r8+1]
        mov     rdx, rbp
        sub     rdx, rcx
        call    tn_put
        leave
        ret

; tn_render(ecx = type)
tn_render:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        lea     rax, [rel tn_int]
        cmp     ecx, TY_INT
        je      .static
        lea     rax, [rel tn_float]
        cmp     ecx, TY_FLOAT
        je      .static
        lea     rax, [rel tn_bool]
        cmp     ecx, TY_BOOL
        je      .static
        lea     rax, [rel tn_string]
        cmp     ecx, TY_STRING
        je      .static
        lea     rax, [rel tn_char]
        cmp     ecx, TY_CHAR
        je      .static
        lea     rax, [rel tn_void]
        cmp     ecx, TY_VOID
        je      .static
        lea     rax, [rel tn_any]
        cmp     ecx, TY_ANY
        je      .static
        lea     rax, [rel tn_err]
        cmp     ecx, TY_ERROR
        je      .static
        lea     rax, [rel tn_null]
        cmp     ecx, TY_NULL
        je      .static
        call    ty_kind
        cmp     eax, TY_PTR
        je      .ptr
        cmp     eax, TY_ARRAY
        je      .array
        cmp     eax, TY_STRUCT
        je      .struct
        cmp     eax, TY_ENUM
        je      .struct
        cmp     eax, TY_NAMED
        je      .named
        lea     rax, [rel tn_unknown]
.static:
        mov     rcx, rax
        call    tn_puts
        jmp     .out
.ptr:
        lea     rcx, [rel tn_ptr]
        call    tn_puts
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        call    tn_render
        lea     rcx, [rel tn_rbr]
        call    tn_puts
        jmp     .out
.array:
        ; element first, then the dimensions outermost first: Int[2][3]
        mov     eax, [rbp-8]
.base:
        mov     [rbp-12], eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .base_found
        mov     ecx, [rbp-12]
        call    ty_elem
        jmp     .base
.base_found:
        mov     ecx, [rbp-12]
        call    tn_render
.dim:
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .out
        lea     rcx, [rel tn_lbr]
        call    tn_puts
        mov     ecx, [rbp-8]
        call    ty_len
        mov     ecx, eax
        call    tn_putn
        lea     rcx, [rel tn_rbr]
        call    tn_puts
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     [rbp-8], eax
        jmp     .dim
.struct:
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     rcx, [rax]
        mov     rdx, [rax+8]
        lea     r8, [rel tn_put]
        call    mod_put_type
        jmp     .out
.named:
        mov     ecx, [rbp-8]
        call    ty_sid
        shl     rax, 4
        lea     rcx, [rel ps_names]
        add     rax, rcx
        mov     rcx, [rax]
        mov     rdx, [rax+8]
        call    mod_plain
        call    tn_put
.out:
        leave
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
        ; SIGNED compare: an unresolved size is -1, and unsigned 'jae' would
        ; treat it as 0xFFFFFFFF, round it to zero bytes and hand out a
        ; [rbp-0] slot that overwrites the saved r10.
        cmp     eax, 8
        jge     .have
        mov     eax, 8
.have:
        add     eax, 7                    ; <= TY_MAX_BYTES+8+7, cannot wrap
        and     eax, -8
        mov     ecx, eax                  ; zero-extends
        mov     rax, [sm_nslot]
        cmp     rax, FRAME_LOCAL_MAX
        ja      .over                     ; already an error: stop growing, no wrap
        add     rax, rcx
        mov     [sm_nslot], rax
        cmp     rax, [sm_maxslot]
        jbe     .done
        mov     [sm_maxslot], rax
.done:
        ret
.over:
        ret

; ---------------------------------------------------------------------------
; sm_scope_kept(rcx = first local index of the scope) -> eax = 1 if the address
;   of any local from there up to sm_nlocal was taken
; ---------------------------------------------------------------------------
sm_scope_kept:
        mov     rax, [sm_nlocal]
.l:
        cmp     rax, rcx
        jbe     .no
        dec     rax
        imul    rdx, rax, LOC_SIZE
        lea     r8, [rel sm_locals]
        cmp     dword [r8+rdx+L_ADDR], 0
        jne     .yes
        jmp     .l
.no:
        xor     eax, eax
        ret
.yes:
        mov     eax, 1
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
; op_spelling(ecx = TT_* operator token) -> rax = NUL-terminated spelling, or 0
; ---------------------------------------------------------------------------
op_spelling:
        lea     rax, [rel os_tab]
.next:
        cmp     dword [rax], 0
        je      .none
        cmp     [rax], ecx
        je      .hit
        add     rax, 16
        jmp     .next
.hit:
        mov     rax, [rax+8]
        ret
.none:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; tail_op_undef(ecx = operator token, edx = operand type)
;   -> dg_tail " operator X is not defined for T"  (E0101, same code as before)
; ---------------------------------------------------------------------------
tail_op_undef:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        call    b2_reset
        mov     ecx, [rbp-8]
        call    op_spelling
        mov     [rbp-24], rax
        test    rax, rax
        jz      .nospell
        lea     rcx, [rel tx_operator]
        call    b2_cstr
        mov     rcx, [rbp-24]
        call    b2_cstr
        lea     rcx, [rel tx_op_undef]
        call    b2_cstr
        jmp     .ty
.nospell:
        lea     rcx, [rel tx_op_undef2]
        call    b2_cstr
.ty:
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

; sm_words() -- `__words[T]()` is a number once the size of T is known
sm_words:
        push    rbx
        mov     rbx, [ast_all]
.node:
        test    rbx, rbx
        jz      .done
        cmp     dword [rbx+NA_KIND], N_INTLIT
        jne     .next
        test    dword [rbx+NA_FLAGS], FL_BOUND
        jz      .next
        and     dword [rbx+NA_FLAGS], ~FL_BOUND
        mov     ecx, [rbx+NA_B]
        call    ty_size
        add     eax, 7
        shr     eax, 3
        mov     [rbx+NA_A], rax
        mov     qword [rbx+NA_B], 0
.next:
        mov     rbx, [rbx+NA_ALL]
        jmp     .node
.done:
        pop     rbx
        ret

; sm_ctx(rcx = N_FN) -- it is being checked
sm_ctx:
        mov     rdx, [rcx+NA_A]
        mov     r8d, [rcx+NA_LEN]
        mov     ecx, [rcx+NA_FLAGS]
        jmp     dg_ctx

; sm_drop_generics(rcx = program) -- they have been checked, and there is no code of them;
; nor of instances that nothing calls
sm_drop_generics:
        lea     rdx, [rcx+NA_A]           ; what leads to the declaration
.one:
        mov     rax, [rdx]
        test    rax, rax
        jz      .done
        cmp     dword [rax+NA_KIND], N_FN
        jne     .keep
        mov     ecx, [rax+NA_FLAGS]
        test    ecx, FL_GENERIC
        jnz     .drop
        test    ecx, FL_CHECKED
        jnz     .keep
        test    ecx, FL_INST
        jz      .keep
.drop:
        mov     rcx, [rax+NA_NEXT]
        mov     [rdx], rcx
        jmp     .one
.keep:
        lea     rdx, [rax+NA_NEXT]
        jmp     .one
.done:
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
        mov     qword [sm_nslot], 8
        mov     qword [sm_maxslot], 8
        mov     qword [sm_main], 0
        mov     qword [sm_nglobal], 0
        mov     [rbp-32], rcx
        mov     [sm_prog], rcx

        ; the tree must be shallow enough for every later pass to recurse over
        mov     rcx, [rbp-32]
        call    sm_depth_check
        test    eax, eax
        jnz     .types_ok

        mov     rcx, FN_SIZE*8192
        call    arena_alloc
        mov     [sm_fns], rax
        mov     rcx, GLOB_SIZE*1024
        call    arena_alloc
        mov     [sm_globals], rax

        mov     rcx, ST_SIZE*MAX_STRUCT
        call    arena_alloc
        mov     [sm_structs], rax
        mov     rcx, MAX_FIELDS*FLD_SIZE
        call    arena_alloc
        mov     [sm_fields], rax
        mov     dword [sm_enums], 0
        mov     rcx, MAX_NAMES*8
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
        call    sm_words
        xor     ecx, ecx
        call    dg_ctx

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
        call    sm_ctx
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
        cmp     qword [sm_nfunc], 8192
        jae     .too_many_fns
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
        mov     [rbp-72], rdx
        mov     [rbp-80], rcx
        mov     rcx, r12
        mov     edx, [r12+NA_D]
        mov     r8d, [r12+NA_FLAGS]
        call    mod_exposed
        mov     rbx, [r12+NA_B]
.p1_seen:
        test    rbx, rbx
        jz      .p1_exposed
        mov     rcx, rbx
        mov     edx, [rbx+NA_TTYPE]
        mov     r8d, [r12+NA_FLAGS]
        call    mod_exposed
        mov     rbx, [rbx+NA_NEXT]
        jmp     .p1_seen
.p1_exposed:
        mov     rdx, [rbp-72]
        mov     rcx, [rbp-80]
.p1_param:
        test    rcx, rcx
        jz      .p1_param_done
        inc     dword [sm_paramcount]
        ; F_PTYPES has MAX_PARAMS slots; sm_paramcount carries the true count
        ; for E0200.
        cmp     r13d, MAX_PARAMS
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
        cmp     eax, MAX_PARAMS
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
        ; the entry stub passes no result destination
        mov     ecx, [r12+NA_D]
        call    sm_is_agg
        test    eax, eax
        jz      .main_ret_ok
        lea     rcx, [rel t_main_ret]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_AGGVAL
        call    err_node
.main_ret_ok:
        cmp     qword [r12+NA_B], 0
        je      .p1_next
        lea     rcx, [rel t_main_params]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_ARGS
        call    err_node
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
        cmp     qword [sm_nglobal], 1024
        jae     .too_many_globals
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        mov     r8d, [r12+NA_FLAGS]
        call    mod_exposed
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
        xor     ecx, ecx
        call    dg_ctx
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
        xor     r13d, r13d                ; has this round found any?
.pass2:
        test    r12, r12
        jz      .round
        cmp     dword [r12+NA_KIND], N_FN
        jne     .p2_next
        mov     eax, [r12+NA_FLAGS]
        test    eax, FL_CHECKED
        jnz     .p2_next
        test    eax, FL_INST
        jz      .p2_check
        test    eax, FL_USED              ; nothing has called it so far
        jz      .p2_next
.p2_check:
        or      dword [r12+NA_FLAGS], FL_CHECKED
        mov     r13d, 1
        mov     rcx, r12
        call    check_fn
.p2_next:
        mov     r12, [r12+NA_NEXT]
        jmp     .pass2
.round:
        test    r13d, r13d
        jnz     .have_main
        jmp     .escape_all
.too_many_fns:
        lea     rcx, [rel t_many_fns]
        jmp     .too_many_decls
.too_many_globals:
        lea     rcx, [rel t_many_globals]
.too_many_decls:
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        jmp     .pass2_done
.escape_all:
        call    sm_escape_all             ; pointer lifetimes, after every body is checked
.pass2_done:
        xor     ecx, ecx
        call    dg_ctx
        mov     rcx, [rbp-32]
        call    sm_drop_generics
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
        call    sm_erase
        mov     rax, [sm_errs]
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ===========================================================================
; struct table
;   struct entry (64 bytes): +0 name ptr, +8 name len, +16 size (-1 = unknown),
;                            +24 first field index (i32) / +28 field count (i32)
;                            +32 an enum: its type, else 0
;                            +40 an enum: N_IDENT naming the function for its text
;   field  entry (32 bytes): +0 name ptr, +8 name len, +16 type idx, +24 offset, or
;                            the number of a value of an enum
; ===========================================================================

sm_struct_at:
        ; ecx = struct id -> rax = entry
        mov     eax, ecx
        shl     rax, 6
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
        test    dword [r12+NA_FLAGS], FL_ENUM
        jz      .sorted
        mov     dword [sm_enums], 1
        mov     qword [r13+16], 8
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    ps_name_id
        cmp     eax, -1
        je      .too_many_names
        mov     ecx, eax
        call    ty_named
        mov     [r13+ST_ENUM], eax
.sorted:
        ; copy fields
        mov     rbx, [r12+NA_C]
.fld:
        test    rbx, rbx
        jz      .fld_done
        ; --- duplicate field name? Look among the fields already accepted for
        ; this struct (id = sm_nstruct, incremented only at .fld_done; +28 is
        ; the count of stored fields, so the lookup sees exactly those).
        cmp     dword [r13+ST_ENUM], 0
        jne     .value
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
; an enum: neither the name nor the number twice
.value:
        mov     ecx, [sm_nstruct]
        mov     rdx, [rbx+NA_B]
        mov     r8d, [rbx+NA_LEN]
        call    sm_field_lookup
        test    rax, rax
        jnz     .value_dup
        mov     edx, [r13+28]
        mov     ecx, [r13+24]
        call    sm_field_at
        mov     rcx, [rbx+NA_D]
.number:
        test    edx, edx
        jz      .fld_store
        cmp     [rax+24], rcx
        je      .value_dup
        add     rax, FLD_SIZE
        dec     edx
        jmp     .number
.value_dup:
        lea     rcx, [rel t_dup_value]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_REDEF_STRUCT
        call    err_node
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
        mov     ecx, [r13+ST_ENUM]
        test    ecx, ecx
        jz      .fld_stored
        mov     [rax+16], ecx
        mov     rcx, [rbx+NA_D]
        mov     [rax+24], rcx
.fld_stored:
        inc     qword [sm_nfield]
        inc     dword [r13+28]
.fld_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .fld
.fld_done:
        inc     qword [sm_nstruct]
        cmp     dword [r13+ST_ENUM], 0
        je      .methods
        mov     rcx, r12
        mov     rdx, r13
        call    sm_enum_text
        jmp     .next
; a method called as a field
.methods:
        mov     rbx, [r12+NA_NEXT]
.method:
        test    rbx, rbx
        jz      .next
        cmp     dword [rbx+NA_KIND], N_FN
        jne     .next
        test    dword [rbx+NA_FLAGS], FL_METHOD
        jz      .next
        mov     rcx, [rbx+NA_A]
        mov     edx, [rbx+NA_LEN]
        call    mod_plain
.short:
        inc     rcx                       ; behind the dot
        dec     rdx
        cmp     byte [rcx-1], '.'
        jne     .short
        mov     r8, rdx
        mov     rdx, rcx
        mov     ecx, [sm_nstruct]
        dec     ecx
        call    sm_field_lookup
        test    rax, rax
        jz      .method_next
        lea     rcx, [rel t_dup_field]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_REDEF_STRUCT
        call    err_node
.method_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .method
.too_many_names:
        lea     rcx, [rel t_type_names]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        jmp     .done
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
        lea     rax, [rel t_dup_type]
        test    dword [r12+NA_FLAGS], FL_ENUM
        cmovnz  rcx, rax
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDEF_STRUCT
        call    err_node
        ; its methods are not looked at
.drop:
        mov     rax, [r12+NA_NEXT]
        test    rax, rax
        jz      .next
        cmp     dword [rax+NA_KIND], N_FN
        jne     .next
        test    dword [rax+NA_FLAGS], FL_METHOD
        jz      .next
        mov     rax, [rax+NA_NEXT]
        mov     [r12+NA_NEXT], rax
        jmp     .drop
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
; sm_enum_text(rcx = N_STRUCT of an enum, rdx = its entry) -- put behind it
;   process Color.text(Color v) -> String {
;       Int n = v; if (n == 0) { return "Red"; } ... return "" + n; }
;   The same as enum_text_fn() in selfhost/30_parser.ast.
; ---------------------------------------------------------------------------
sm_enum_text:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], r14
        mov     rbx, rcx
        mov     r13, rdx
        ; its name, as a token and as a node for the calls
        mov     ecx, [r13+8]
        add     ecx, TK_SIZE + 8
        call    arena_alloc
        mov     r14, rax
        lea     r8, [rax+TK_SIZE]
        mov     dword [r14+TK_TYPE], TT_IDENT
        mov     [r14+TK_PTR], r8
        mov     rdx, [r13]
        mov     r9d, [r13+8]
        xor     ecx, ecx
.copy:
        mov     al, [rdx+rcx]
        mov     [r8+rcx], al
        inc     ecx
        cmp     ecx, r9d
        jb      .copy
        mov     dword [r8+rcx], '.tex'
        mov     byte [r8+rcx+4], 't'
        add     ecx, 5
        mov     [r14+TK_LEN], ecx
        mov     ecx, N_IDENT
        mov     rdx, rbx
        call    each_node
        mov     [rax+NA_A], r14
        mov     rcx, [r14+TK_PTR]
        mov     [rax+NA_B], rcx
        mov     ecx, [r14+TK_LEN]
        mov     [rax+NA_LEN], ecx
        mov     [r13+ST_TEXT], rax
        ; the function, its parameter and n
        mov     ecx, N_FN
        mov     rdx, rbx
        call    each_node
        mov     r12, rax
        mov     rcx, [r14+TK_PTR]
        mov     [r12+NA_A], rcx
        mov     ecx, [r14+TK_LEN]
        mov     [r12+NA_LEN], ecx
        mov     qword [r12+NA_D], TY_STRING
        mov     qword [each_first], 0
        xor     ecx, ecx
        mov     rdx, rbx
        mov     r8d, FL_PARAM
        call    each_decl
        mov     ecx, [r13+ST_ENUM]
        mov     [rax+NA_TTYPE], ecx
        mov     [r12+NA_B], rax
        mov     qword [each_first], 0
        mov     rcx, rax
        mov     rdx, rbx
        call    each_var
        mov     rcx, rax
        mov     rdx, rbx
        xor     r8d, r8d
        call    each_decl
        mov     [rbp-40], rax
        mov     r14, [rbx+NA_C]
.value:
        test    r14, r14
        jz      .values_done
        mov     ecx, N_BINOP
        mov     rdx, rbx
        call    each_node
        mov     [rbp-48], rax
        mov     dword [rax+NA_OP], TT_EQ
        mov     rcx, [rbp-40]
        mov     rdx, rbx
        call    each_var
        mov     rcx, [rbp-48]
        mov     [rcx+NA_A], rax
        mov     ecx, N_INTLIT
        mov     rdx, rbx
        call    each_node
        mov     dword [rax+NA_TTYPE], TY_INT
        mov     rcx, [r14+NA_D]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-48]
        mov     [rcx+NA_B], rax
        mov     ecx, N_IF
        mov     rdx, rbx
        call    each_node
        mov     [rbp-56], rax
        mov     rcx, [rbp-48]
        mov     [rax+NA_A], rcx
        mov     ecx, N_STRLIT
        mov     rdx, rbx
        call    each_node
        mov     [rbp-48], rax
        mov     dword [rax+NA_TTYPE], TY_STRING
        mov     rcx, [r14+NA_B]
        mov     [rax+NA_A], rcx
        mov     ecx, [r14+NA_LEN]
        mov     [rax+NA_LEN], ecx
        mov     ecx, N_RETURN
        mov     rdx, rbx
        call    each_node
        mov     rcx, [rbp-48]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-56]
        mov     [rcx+NA_B], rax
        call    each_add
        mov     r14, [r14+NA_NEXT]
        jmp     .value
.values_done:
        mov     ecx, N_BINOP
        mov     rdx, rbx
        call    each_node
        mov     [rbp-48], rax
        mov     dword [rax+NA_OP], TT_PLUS
        mov     rcx, [rbp-40]
        mov     rdx, rbx
        call    each_var
        mov     rcx, [rbp-48]
        mov     [rcx+NA_B], rax
        mov     ecx, N_STRLIT
        mov     rdx, rbx
        call    each_node
        mov     dword [rax+NA_TTYPE], TY_STRING
        lea     rcx, [rel t_empty_text]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-48]
        mov     [rcx+NA_A], rax
        mov     ecx, N_RETURN
        mov     rdx, rbx
        call    each_node
        mov     rcx, [rbp-48]
        mov     [rax+NA_A], rcx
        mov     rcx, rax
        call    each_add
        mov     ecx, N_BLOCK
        mov     rdx, rbx
        call    each_node
        mov     rcx, [each_first]
        mov     [rax+NA_A], rcx
        mov     [r12+NA_C], rax
        mov     rcx, [rbx+NA_NEXT]
        mov     [r12+NA_NEXT], rcx
        mov     [rbx+NA_NEXT], r12
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        mov     r14, [rbp-32]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_erase() -- behind the checker an enum is an Int: no later pass knows of them
; ---------------------------------------------------------------------------
sm_erase:
        cmp     qword [sm_errs], 0
        jne     .none
        cmp     dword [sm_enums], 0
        jne     .go
.none:
        ret
.go:
        push    rbx
        push    rsi
        push    rdi
        sub     rsp, 32
        call    ty_erase
        mov     rbx, [ast_all]
.node:
        test    rbx, rbx
        jz      .nodes_done
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_erased
        mov     [rbx+NA_TTYPE], eax
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_INTLIT
        jne     .not_value
        mov     qword [rbx+NA_D], 0
.not_value:
        cmp     eax, N_NEW
        jne     .not_new
        mov     ecx, [rbx+NA_C]
        call    ty_erased
        mov     [rbx+NA_C], rax
        jmp     .next
.not_new:
        cmp     eax, N_FN
        jne     .next
        mov     ecx, [rbx+NA_D]
        call    ty_erased
        mov     [rbx+NA_D], rax
.next:
        mov     rbx, [rbx+NA_ALL]
        jmp     .node
.nodes_done:
        mov     rbx, [sm_fields]
        mov     esi, [sm_nfield]
.field:
        test    esi, esi
        jz      .fields_done
        mov     ecx, [rbx+16]
        call    ty_erased
        mov     [rbx+16], eax
        add     rbx, FLD_SIZE
        dec     esi
        jmp     .field
.fields_done:
        mov     rbx, [sm_globals]
        mov     esi, [sm_nglobal]
.global:
        test    esi, esi
        jz      .globals_done
        mov     ecx, [rbx+G_TYPE]
        call    ty_erased
        mov     [rbx+G_TYPE], eax
        add     rbx, GLOB_SIZE
        dec     esi
        jmp     .global
.globals_done:
        mov     rbx, [sm_fns]
        mov     esi, [sm_nfunc]
.fn:
        test    esi, esi
        jz      .out
        mov     ecx, [rbx+F_RET]
        call    ty_erased
        mov     [rbx+F_RET], eax
        mov     edi, MAX_PARAMS - 1
.param:
        mov     ecx, [rbx+F_PTYPES+rdi*4]
        call    ty_erased
        mov     [rbx+F_PTYPES+rdi*4], eax
        dec     edi
        jns     .param
        add     rbx, FN_SIZE
        dec     esi
        jmp     .fn
.out:
        add     rsp, 32
        pop     rdi
        pop     rsi
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; sm_enum_value(rcx = N_MEMBER with an N_TYPE in front of the dot) -> eax = type;
;   the node becomes the number
; ---------------------------------------------------------------------------
sm_enum_value:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    mod_typed
        mov     rcx, [rbp-8]
        mov     rax, [rcx+NA_A]
        mov     rdx, [rcx+NA_B]
        mov     ecx, [rax+NA_D]
        cmp     ecx, -3
        je      .no_enum
        test    ecx, ecx
        js      .err                      ; reported
        call    sm_struct_at
        cmp     dword [rax+ST_ENUM], 0
        je      .struct                   ; `List[Int].size`
        mov     rcx, [rbp-8]
        mov     rax, [rcx+NA_A]
        mov     rdx, [rcx+NA_B]
        mov     ecx, [rax+NA_D]
        mov     r8d, [rdx+TK_LEN]
        mov     rdx, [rdx+TK_PTR]
        call    sm_field_lookup
        test    rax, rax
        jz      .unknown
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+NA_A]
        call    mod_span
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    sm_be_variant
        leave
        ret
.struct:
        lea     rcx, [rel t_struct_value]
        jmp     .bad
.no_enum:
        lea     rcx, [rel t_only_enum]
        jmp     .bad
.unknown:
        lea     rcx, [rel t_no_value]
.bad:
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_NOFIELD
        call    err_node
.err:
        mov     eax, TY_ERROR
        leave
        ret

; sm_be_variant(rcx = node, rdx = field entry) -> eax = the type of the enum, which is
; also in NA_D
sm_be_variant:
        mov     dword [rcx+NA_KIND], N_INTLIT
        mov     rax, [rdx+24]
        mov     [rcx+NA_A], rax
        mov     qword [rcx+NA_B], 0
        mov     eax, [rdx+16]
        mov     [rcx+NA_D], rax
        mov     [rcx+NA_TTYPE], eax
        ret

; sm_enum_literal(rcx = initialiser of a global): `Color.Red` is a literal too
; -> eax = 0 when it is a wrong one, which was reported
sm_enum_literal:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        cmp     dword [rcx+NA_KIND], N_MEMBER
        jne     .fine
        call    mod_enum
        test    eax, eax
        jz      .fine
        mov     rcx, [rbp-8]
        call    sm_enum_value
        cmp     eax, TY_ERROR
        jne     .fine
        xor     eax, eax
        leave
        ret
.fine:
        mov     eax, 1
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
        cmp     eax, MAX_NAMES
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
        mov     r8, [rax+16]
        mov     r9d, TY_STRUCT
        mov     ecx, TY_ENUM
        cmp     dword [rax+ST_ENUM], 0
        cmovne  r9d, ecx
        mov     ecx, ebx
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
        cmp     dword [r12+ST_ENUM], 0
        jne     .off_next                  ; numbers, not offsets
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
        test    dword [r12+NA_FLAGS], FL_ENUM
        jnz     .next
        mov     rcx, [r12+NA_B]
        mov     edx, [r12+NA_LEN]
        call    sm_find_struct
        cmp     rax, -1
        je      .next
        mov     [rbp-48], rax             ; struct id
        mov     ecx, [r12+NA_FLAGS]
        and     ecx, FL_INST
        mov     rdx, [r12+NA_B]
        mov     r8d, [r12+NA_LEN]
        call    dg_ctx
        mov     rax, [rbp-48]
        mov     ecx, eax
        call    sm_struct_is_rec
        mov     [rbp-60], eax             ; 1: contains itself (E0118 below)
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
        cmp     dword [rbp-60], 0
        jne     .uf_step                  ; a recursive struct gets E0118 only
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
        mov     rcx, rbx
        mov     edx, [rbx+NA_TTYPE]
        call    sm_check_value_type
        mov     rcx, rbx
        mov     edx, [rbx+NA_TTYPE]
        call    sm_check_pointee
        mov     rcx, rbx
        mov     edx, [rbx+NA_TTYPE]
        mov     r8d, [r12+NA_FLAGS]
        call    mod_exposed
        mov     rbx, [rbx+NA_NEXT]
        jmp     .uf
.uf_done:
        cmp     dword [rbp-60], 0
        jne     .size_checked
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
        ; reported above: a use of the field must not be reported again
        mov     ecx, [rbp-52]
        call    sm_field_at
        mov     ecx, [rax+16]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .known
        mov     ecx, [rbp-52]
        call    sm_field_at
        mov     dword [rax+16], TY_ERROR
.known:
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
; sm_struct_is_rec(ecx = struct id) -> eax = 1 when it contains itself inline
; ---------------------------------------------------------------------------
sm_struct_is_rec:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-4], ecx
        call    sm_struct_at
        mov     ecx, [rax+24]
        mov     [rbp-8], ecx              ; field cursor
        mov     ecx, [rax+28]
        mov     [rbp-12], ecx             ; fields left
.f:
        cmp     dword [rbp-12], 0
        jle     .no
        mov     ecx, [rbp-8]
        call    sm_field_at
        mov     ecx, [rax+16]
        mov     edx, [rbp-4]
        xor     r8d, r8d
        call    sm_ty_reaches
        test    eax, eax
        jnz     .yes
        inc     dword [rbp-8]
        dec     dword [rbp-12]
        jmp     .f
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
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
        cmp     r8d, TY_MAX                 ; no type chain is longer
        jae     .no
        call    ty_kind
        cmp     eax, TY_NAMED
        je      .yes
        cmp     eax, TY_PTR
        je      .inner
        cmp     eax, TY_ARRAY
        jne     .no
.inner:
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
        cmp     r8d, MAX_STRUCT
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
        cmp     eax, TY_PTR
        je      .down
        cmp     eax, TY_ARRAY
        jne     .named
.down:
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
        call    mod_plain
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
; sm_void_base(ecx = type) -> eax = 1 for Void or any array of Void
; ---------------------------------------------------------------------------
sm_void_base:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-4], ecx
.walk:
        mov     ecx, [rbp-4]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .base
        mov     ecx, [rbp-4]
        call    ty_elem
        mov     [rbp-4], eax
        jmp     .walk
.base:
        xor     eax, eax
        cmp     dword [rbp-4], TY_VOID
        sete    al
        leave
        ret

; ---------------------------------------------------------------------------
; sm_new_vid(rcx = variable node) -> eax = id unique within the function
;   The escape analysis keys its bitmap by this id, not by frame offset: slots
;   are reused by sibling blocks and the frame can be 32 MiB.
; ---------------------------------------------------------------------------
sm_new_vid:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     eax, [sm_nvar]
        cmp     eax, MAX_VARS
        jae     .many
        mov     rcx, [rbp-8]
        lea     rdx, [rel sm_vnode]
        mov     [rdx+rax*8], rcx
        lea     rdx, [rel sm_vused]
        mov     byte [rdx+rax], 0
        inc     dword [sm_nvar]
        leave
        ret
.many:
        lea     rcx, [rel t_nvars]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_FRAME
        call    err_node
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_frame(rcx = node) -- E0201 once the locals no longer fit
; ---------------------------------------------------------------------------
sm_check_frame:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        cmp     qword [sm_nslot], FRAME_LOCAL_MAX
        jbe     .done
        lea     rcx, [rel t_frame]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_FRAME
        call    err_node
        mov     qword [sm_nslot], 8       ; once is enough: count anew
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_call_block(rcx = checked N_CALL of a user function)
;   Reserves the locals that hold this call site's struct result, then its
;   copies of struct and array arguments in argument order; the base goes in NA_SLOT.
;   Codegen walks the block with the same per-argument rounding.
; ---------------------------------------------------------------------------
sm_call_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], rcx
        mov     dword [rbp-20], 0          ; bytes needed
        mov     ecx, [rcx+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jz      .no_result
        mov     rcx, [rbp-16]
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_size
        cmp     eax, 8
        jge     .round_result
        mov     eax, 8
.round_result:
        add     eax, 7
        and     eax, -8
        mov     [rbp-20], eax
.no_result:
        mov     rcx, [rbp-16]
        mov     rbx, [rcx+NA_B]
.arg:
        test    rbx, rbx
        jz      .sized
        mov     ecx, [rbx+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jz      .next
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_size
        cmp     eax, 8                     ; signed, as in sm_slot_bytes
        jge     .round
        mov     eax, 8
.round:
        add     eax, 7
        and     eax, -8
        add     [rbp-20], eax
.next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .arg
.sized:
        mov     eax, [rbp-20]
        test    eax, eax
        jz      .done
        call    sm_slot_bytes
        mov     rcx, [rbp-16]
        mov     [rcx+NA_SLOT], eax
        call    sm_check_frame
.done:
        mov     rbx, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_has_effects(rcx = expression) -> eax = 1 if evaluating it can write memory
; ---------------------------------------------------------------------------
sm_has_effects:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        test    rcx, rcx
        jz      .no
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_CALL
        je      .yes
        cmp     eax, N_ARRAY
        je      .yes
        cmp     eax, N_ASSIGN
        je      .yes
        cmp     eax, N_INCDEC
        je      .yes
        cmp     eax, N_MEMBER
        je      .one
        cmp     eax, N_ADDR
        je      .one
        cmp     eax, N_DEREF
        je      .one
        cmp     eax, N_UNOP
        je      .one
        cmp     eax, N_INDEX
        je      .two
        cmp     eax, N_BINOP
        je      .two
        jmp     .no
.two:
        mov     rcx, [rcx+NA_B]
        call    sm_has_effects
        test    eax, eax
        jnz     .yes
.one:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_has_effects
        leave
        ret
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sm_snapshot_block(rcx = checked aggregate N_ASSIGN)
;   The backend takes the source address before it evaluates the destination.
;   If that evaluation can write (or free) the source, reserve a local to hold
;   the source bytes first and record it in NA_SLOT. A source inside a call
;   result is already private to this frame.
; ---------------------------------------------------------------------------
sm_snapshot_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    sm_has_effects
        test    eax, eax
        jz      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_CALL
        je      .done
        cmp     dword [rax+NA_KIND], N_ARRAY
        je      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_size
        call    sm_slot_bytes
        mov     rcx, [rbp-8]
        mov     [rcx+NA_SLOT], eax
        call    sm_check_frame
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_require_place(rcx = struct-valued expression)
;   The backend copies structs by address, so the source must have one: a
;   variable, or a field chain rooted at a variable. Anything else (e.g. the
;   result of an assignment) has no address and would copy from a wild pointer.
;   N_CALL has one: its result temporary in the caller's frame.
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
        cmp     dword [rcx+NA_KIND], N_ARRAY
        je      .done
        cmp     dword [rcx+NA_KIND], N_DEREF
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
;   A constant stays constant through its fields. The walk ends at a `*p`:
;   `const` covers a pointer, not what it points to.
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
        mov     eax, [r12+NA_LINE]
        shr     eax, MOD_SHIFT
        mov     [mod_cur], eax
        test    dword [r12+NA_FLAGS], FL_LET
        jz      .has_type
        ; the type of the literal
        mov     rbx, [r12+NA_C]
        mov     rcx, rbx
        call    sm_enum_literal
        test    eax, eax
        jz      .let_wrong
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_ARRAY
        je      .let_array
        cmp     eax, N_UNOP
        jne     .let_lit
        cmp     dword [rbx+NA_OP], TT_MINUS
        jne     .let_bad
        mov     rbx, [rbx+NA_A]
        mov     eax, [rbx+NA_KIND]
        jmp     .let_num
.let_lit:
        cmp     eax, N_NULL
        je      .let_null
        cmp     eax, N_BOOLLIT
        je      .let_type
        cmp     eax, N_CHARLIT
        je      .let_type
        cmp     eax, N_STRLIT
        je      .let_type
.let_num:
        cmp     eax, N_INTLIT
        je      .let_type
        cmp     eax, N_FLOATLIT
        je      .let_type
.let_bad:
        mov     dword [r12+NA_TTYPE], TY_ERROR
        jmp     .not_lit
.let_wrong:
        mov     dword [r12+NA_TTYPE], TY_ERROR
        jmp     .done
.let_null:
        mov     dword [r12+NA_TTYPE], TY_ERROR
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_NULL
        call    err_node
        jmp     .done
.let_array:
        mov     rcx, rbx
        xor     edx, edx
        call    sm_global_array
        mov     [r12+NA_TTYPE], eax
        cmp     eax, TY_ERROR
        je      .done
        jmp     .has_type
.void:
        mov     dword [r12+NA_TTYPE], TY_ERROR    ; one mistake, one error
        jmp     .done
.let_type:
        mov     eax, [rbx+NA_TTYPE]
        mov     [r12+NA_TTYPE], eax
.has_type:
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
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_pointee
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_value_type
        test    eax, eax
        jnz     .void
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_ANY
        je      .any
        mov     rbx, [r12+NA_C]
        test    rbx, rbx
        jz      .done
        mov     rcx, rbx
        call    sm_enum_literal
        test    eax, eax
        jz      .done
        cmp     dword [rbx+NA_KIND], N_ARRAY
        je      .array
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
        cmp     eax, N_NULL
        je      .typed
        jmp     .not_lit
.array:
        test    dword [r12+NA_FLAGS], FL_LET
        jnz     .done                         ; it gave the type
        mov     rcx, rbx
        mov     edx, [r12+NA_TTYPE]
        call    sm_global_array
        cmp     eax, TY_ERROR
        je      .done
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, eax
        call    types_assignable
        test    eax, eax
        jz      .mismatch
        jmp     .done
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
        mov     dword [r12+NA_TTYPE], TY_ERROR  ; reported once: no follow-ons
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
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbx+NA_TTYPE]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        mov     rcx, r12
        call    err_node
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_global_array(rcx = N_ARRAY, edx = wanted type or 0) -> eax = its type, TY_ERROR
;   when reported. Every value in it becomes a literal with its final bits.
; ---------------------------------------------------------------------------
sm_global_array:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-12], edx
        call    sm_literals
        test    eax, eax
        jz      .bad
        mov     rcx, [rbp-8]
        mov     edx, [rbp-12]
        call    sm_array
        mov     [rbp-12], eax
        cmp     eax, TY_ERROR
        je      .bad
        mov     rcx, [rbp-8]
        call    sm_widen_literals
        mov     eax, [rbp-12]
        leave
        ret
.bad:
        mov     eax, TY_ERROR
        leave
        ret

; sm_literals(rcx = N_ARRAY) -> eax = 1 if it holds nothing but literals, else reported.
; `-1` becomes one literal
sm_literals:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        mov     rbx, [rcx+NA_B]
.value:
        test    rbx, rbx
        jz      .all
        mov     rcx, rbx
        call    sm_enum_literal
        test    eax, eax
        jz      .out
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_ARRAY
        je      .array
        cmp     eax, N_UNOP
        je      .minus
        cmp     eax, N_INTLIT
        je      .next
        cmp     eax, N_FLOATLIT
        je      .next
        cmp     eax, N_BOOLLIT
        je      .next
        cmp     eax, N_CHARLIT
        je      .next
        cmp     eax, N_STRLIT
        je      .next
        cmp     eax, N_NULL
        je      .next
.bad:
        lea     rcx, [rel t_glob_lit]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_UNIMPL
        call    err_node
        xor     eax, eax
        jmp     .out
.array:
        mov     rcx, rbx
        call    sm_literals
        test    eax, eax
        jz      .out
        jmp     .next
.minus:
        cmp     dword [rbx+NA_OP], TT_MINUS
        jne     .bad
        mov     rcx, [rbx+NA_A]
        mov     rax, [rcx+NA_A]
        mov     edx, [rcx+NA_KIND]
        cmp     edx, N_INTLIT
        jne     .minus_float
        neg     rax
        jmp     .fold
.minus_float:
        cmp     edx, N_FLOATLIT
        jne     .bad
        btc     rax, 63
.fold:
        mov     [rbx+NA_KIND], edx
        mov     [rbx+NA_A], rax
.next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .value
.all:
        mov     eax, 1
.out:
        mov     rbx, [rbp-8]
        leave
        ret

; sm_widen_literals(rcx = checked N_ARRAY) -- an Int among Floats becomes one
sm_widen_literals:
        push    rbx
        sub     rsp, 32
        mov     rbx, [rcx+NA_B]
.value:
        test    rbx, rbx
        jz      .done
        cmp     dword [rbx+NA_KIND], N_ARRAY
        jne     .single
        mov     rcx, rbx
        call    sm_widen_literals
        jmp     .next
.single:
        test    dword [rbx+NA_FLAGS], FL_TOFLOAT
        jz      .next
        cvtsi2sd xmm0, qword [rbx+NA_A]
        movq    [rbx+NA_A], xmm0
        mov     dword [rbx+NA_KIND], N_FLOATLIT
        mov     dword [rbx+NA_TTYPE], TY_FLOAT
        and     dword [rbx+NA_FLAGS], ~FL_TOFLOAT
.next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .value
.done:
        add     rsp, 32
        pop     rbx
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
        call    sm_ctx
        mov     rcx, [rbp-32]
        mov     eax, [rcx+NA_LINE]
        shr     eax, MOD_SHIFT
        mov     [mod_cur], eax
        mov     qword [sm_nlocal], 0
        mov     qword [sm_nslot], 8           ; [rbp-8] is the saved r10
        mov     qword [sm_maxslot], 8
        mov     dword [sm_nvar], 0
        mov     dword [sm_kept], 0
        mov     qword [sm_maxlocal], 0
        mov     dword [sm_loopdepth], 0
        mov     dword [sm_incase], 0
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
        call    sm_lookup_local            ; only the earlier parameters so far
        test    rax, rax
        jz      .name_ok
        lea     rcx, [rel t_redecl]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDECL
        call    err_node
.name_ok:
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_value_type
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_size
        test    eax, eax
        jz      .not_void
        mov     dword [r12+NA_TTYPE], TY_ERROR  ; no follow-on frame error
.not_void:
        mov     rdi, [rbp-40]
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
        mov     dword [r12+NA_TTYPE], TY_ERROR
        mov     rdi, [rbp-40]
.type_ok:
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_pointee
        ; a struct or array parameter is the address of the caller's copy
        mov     ecx, [r12+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jz      .by_value_ok
        or      dword [r12+NA_FLAGS], FL_BYREF
.by_value_ok:
        mov     rdi, [rbp-40]
        mov     eax, [r12+NA_TTYPE]
        mov     [rdi+L_TYPE], eax
        mov     ecx, eax
        call    ty_size
        test    dword [r12+NA_FLAGS], FL_BYREF
        jz      .param_sized
        mov     eax, 8
.param_sized:
        call    sm_slot_bytes
        mov     [rdi+L_SLOT], eax
        mov     [r12+NA_SLOT], eax
        mov     rcx, r12
        call    sm_new_vid
        mov     rdi, [rbp-40]
        mov     [rdi+L_VID], eax
        mov     [r12+NA_VID], eax
        mov     eax, [r12+NA_FLAGS]
        mov     [rdi+L_FLAGS], eax
        mov     [rdi+L_NODE], r12
        mov     dword [rdi+L_USED], 0
        mov     dword [rdi+L_ADDR], 0
        inc     qword [sm_nlocal]
        call    sm_track_max
        mov     rcx, r12
        call    sm_check_frame
        mov     r12, [r12+NA_NEXT]
        jmp     .param
.params_done:
        ; --- return type: must exist, and must not be an aggregate
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .ret_known
        lea     rcx, [rel t_unknown_type]
        call    tail_str
        mov     rcx, [rbp-32]
        mov     edx, E_TYPE_NAME
        call    err_node
        mov     rcx, [rbp-32]
        mov     dword [rcx+NA_D], TY_ERROR
.ret_known:
        mov     rcx, [rbp-32]
        mov     edx, [rcx+NA_D]
        call    sm_check_pointee
        mov     [rbp-48], eax             ; 1: nothing promised, or no usable type
        ; plain `-> Void` is fine; AnyType, and arrays of Void or AnyType, are not
        mov     rax, [rbp-32]
        mov     edx, [rax+NA_D]
        cmp     edx, TY_VOID
        je      .ret_void
        mov     rcx, rax
        call    sm_check_value_type
        or      [rbp-48], eax
        mov     rcx, [rbp-32]
        mov     edx, [rcx+NA_D]
        call    sm_check_size
        or      [rbp-48], eax
        jmp     .ret_type_ok
.ret_void:
        mov     dword [rbp-48], 1
.ret_type_ok:
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .body_done
        call    check_block
.body_done:
        mov     rax, [sm_maxslot]
        add     rax, 15
        and     rax, -16
        mov     rcx, [rbp-32]
        mov     [rcx+NA_FRAME], eax       ; locals incl. the r10 save, 16-aligned
        call    sm_fn_record              ; the escape check runs after every body (summaries)
        test    rax, rax
        jz      .no_record
        mov     ecx, [sm_nvar]
        mov     [rax+F_NVAR], ecx
.no_record:
        ; a value is promised, but the end of the body can be reached
        mov     rcx, [rbp-32]
        test    dword [rcx+NA_FLAGS], FL_EXTERN
        jnz     .returns
        cmp     dword [rbp-48], 0
        jne     .returns
        cmp     dword [rcx+NA_D], TY_ERROR
        je      .returns
        mov     rcx, [rcx+NA_C]
        call    sm_ends
        test    eax, eax
        jnz     .returns
        lea     rcx, [rel t_noreturn]
        call    tail_str
        mov     rcx, [rbp-32]
        mov     edx, W_NORETURN
        call    warn_node
.returns:
        xor     r12, r12                  ; every variable, in declaration order
        mov     r13d, [sm_nvar]
.warn_loop:
        cmp     r12, r13
        jae     .warn_done
        lea     rax, [rel sm_vused]
        cmp     byte [rax+r12], 0
        jne     .warn_next
        lea     rax, [rel sm_vnode]
        mov     rdi, [rax+r12*8]
        test    rdi, rdi
        jz      .warn_next
        mov     eax, [rdi+NA_FLAGS]
        test    eax, FL_PARAM
        jnz     .warn_next
        mov     rcx, rdi
        call    node_name
        cmp     byte [rax], '_'
        je      .warn_next
        lea     rcx, [rel t_unused]
        call    tail_str
        lea     rax, [rel sm_vnode]
        mov     rcx, [rax+r12*8]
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
; sm_breaks(rcx = statement or 0) -> eax = 1 when a `break` in it leaves the
; loop around it
; ---------------------------------------------------------------------------
sm_breaks:
        push    rbx
        sub     rsp, 32
        xor     eax, eax
        test    rcx, rcx
        jz      .out
        mov     rbx, rcx
        mov     edx, [rbx+NA_KIND]
        cmp     edx, N_BREAK
        je      .yes
        cmp     edx, N_IF
        je      .if
        cmp     edx, N_BLOCK
        jne     .out                      ; a loop keeps its own
        mov     rbx, [rbx+NA_A]
.stmt:
        mov     rcx, rbx
        call    sm_breaks
        test    eax, eax
        jnz     .out
        test    rbx, rbx
        jz      .out
        mov     rbx, [rbx+NA_NEXT]
        jmp     .stmt
.if:
        mov     rcx, [rbx+NA_B]
        call    sm_breaks
        test    eax, eax
        jnz     .out
        mov     rcx, [rbx+NA_C]
        call    sm_breaks
        jmp     .out
.yes:
        mov     eax, 1
.out:
        add     rsp, 32
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; sm_ends(rcx = statement or 0) -> eax = 1 when the place after it is never
; reached. Only by what it is made of: a condition other than `true` may go both
; ways. Every node is looked at once. The same as ends() in selfhost/40_sema.ast.
; ---------------------------------------------------------------------------
sm_ends:
        push    rbx
        sub     rsp, 32
        test    rcx, rcx
        jz      .no
        mov     rbx, rcx
        mov     edx, [rbx+NA_KIND]
        cmp     edx, N_RETURN
        je      .yes
        cmp     edx, N_BLOCK
        je      .block
        cmp     edx, N_IF
        je      .if
        cmp     edx, N_WHILE
        je      .while
        cmp     edx, N_FOR
        je      .for
        cmp     edx, N_EXPRSTMT
        je      .expr
.no:
        xor     eax, eax
        jmp     .out
.yes:
        mov     eax, 1
.out:
        add     rsp, 32
        pop     rbx
        ret
.block:
        mov     rbx, [rbx+NA_A]
.stmt:
        test    rbx, rbx
        jz      .no
        mov     rcx, rbx
        call    sm_ends
        test    eax, eax
        jnz     .out
        mov     rbx, [rbx+NA_NEXT]
        jmp     .stmt
.if:
        mov     rcx, [rbx+NA_B]
        call    sm_ends
        test    dword [rbx+NA_D], IF_LAST
        jnz     .out                      ; it has no other way
        test    eax, eax
        jz      .out
        mov     rcx, [rbx+NA_C]           ; no else: 0, which does not end
        call    sm_ends
        jmp     .out
.while:
        mov     rcx, [rbx+NA_A]
        mov     rbx, [rbx+NA_B]
        test    rcx, rcx
        jz      .no
        jmp     .loop
.for:
        mov     rcx, [rbx+NA_B]
        mov     rbx, [rbx+NA_D]
        test    rcx, rcx
        jz      .forever
.loop:
        cmp     dword [rcx+NA_KIND], N_BOOLLIT
        jne     .no
        cmp     qword [rcx+NA_A], 1
        jne     .no
.forever:
        mov     rcx, rbx
        call    sm_breaks
        xor     eax, 1
        jmp     .out
.expr:                                    ; __exit(...), in a module __exit@N(...)
        mov     rcx, [rbx+NA_A]
        test    rcx, rcx
        jz      .no
        cmp     dword [rcx+NA_KIND], N_CALL
        jne     .no
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .no
        mov     edx, [rcx+NA_LEN]
        mov     rcx, [rcx+NA_B]
        cmp     edx, 6
        jb      .no
        je      .name
        cmp     byte [rcx+6], '@'
        jne     .no
.name:
        cmp     dword [rcx], '__ex'
        jne     .no
        cmp     word [rcx+4], 'it'
        jne     .no
        jmp     .yes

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
        mov     rax, [sm_nslot]
        mov     [rbp-40], rax             ; slots are released with the block ...
        mov     eax, [sm_kept]
        mov     [rbp-56], eax             ; ... unless an address was taken in it
        mov     dword [sm_kept], 0
        mov     dword [rbp-64], 0
        mov     r12, [rcx+NA_A]
.stmt:
        test    r12, r12
        jz      .done
        mov     rax, [sm_nslot]
        mov     [rbp-48], rax
        mov     dword [sm_kept], 0
        mov     rcx, r12
        call    check_stmt
        mov     eax, [sm_kept]
        or      [rbp-64], eax             ; some nested scope kept its slots
        ; call blocks and snapshots die with their statement; a declaration
        ; keeps its own variable (check_vardecl releases the rest)
        cmp     dword [r12+NA_KIND], N_VARDECL
        je      .keep
        cmp     dword [sm_kept], 0
        jne     .keep
        mov     rax, [rbp-48]
        mov     [sm_nslot], rax
.keep:
        mov     r12, [r12+NA_NEXT]
        jmp     .stmt
.done:
        mov     rcx, [rbp-32]
        call    sm_scope_kept
        or      eax, [rbp-64]
        mov     ecx, [rbp-56]
        test    eax, eax
        jz      .release
        or      ecx, 1                    ; the enclosing scope must keep too
        mov     [sm_kept], ecx
        jmp     .names
.release:
        mov     [sm_kept], ecx
        mov     rax, [rbp-40]
        mov     [sm_nslot], rax
.names:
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
        cmp     eax, N_SWITCH
        je      .switch
        cmp     eax, N_BREAK
        je      .st_break
        cmp     eax, N_CONTINUE
        je      .st_cont
        cmp     eax, N_DELETE
        je      .delete
        mov     ecx, eax
        call    dg_ice_node
.delete:
        mov     rcx, [rbp-24]
        call    sm_delete
        jmp     .done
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
        mov     [rbp-32], rcx
        call    mod_bind
        mov     rcx, [rbp-32]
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
        call    mod_bind
        mov     rcx, r12
        mov     edx, [rbp-32]
        call    sm_check_as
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
        mov     ecx, [rbp-40]
        call    sm_is_agg
        test    eax, eax
        jz      .ret_scalar
        mov     rcx, r12
        call    sm_require_place
        jmp     .done
.ret_scalar:
        cmp     dword [rbp-32], TY_FLOAT
        jne     .done
        cmp     dword [rbp-40], TY_INT
        jne     .done
        or      dword [r12+NA_FLAGS], FL_TOFLOAT
        jmp     .done
.ret_mismatch:
        lea     rcx, [rel t_ret]
        call    tail_str
        mov     ecx, [rbp-32]
        mov     edx, [rbp-40]
        mov     r8d, E_RETTYPE
        call    sm_mismatch_code
        mov     [rbp-44], eax
        cmp     eax, E_RETTYPE
        je      .ret_report
        mov     ecx, [rbp-32]
        mov     edx, [rbp-40]
        call    tail_type
.ret_report:
        mov     rcx, r12
        mov     edx, [rbp-44]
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
.switch:
        mov     rcx, [rbp-24]
        call    check_switch
        jmp     .done
.if_case:
        test    dword [rcx+NA_D], IF_WRONG
        jnz     .if_then
        mov     rcx, [rcx+NA_A]
        call    check_expr
        jmp     .if_then
.if:
        mov     rcx, [rbp-24]
        cmp     dword [rcx+NA_D], 0
        jne     .if_case
        mov     rcx, [rcx+NA_A]
        call    check_bool_expr
.if_then:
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
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_B]
        call    sm_loop_body
        jmp     .done
.for:
        mov     rcx, [rbp-24]
        mov     rax, [rcx+NA_A]
        test    rax, rax
        jz      .for_plain
        cmp     dword [rax+NA_KIND], N_VARDECL
        jne     .for_plain
        test    dword [rax+NA_FLAGS], FL_EACH
        jz      .for_plain
        call    check_each
        jmp     .done
.for_plain:
        mov     rax, [sm_nslot]
        mov     [rbp-64], rax
        mov     eax, [sm_kept]
        mov     [rbp-72], eax
        mov     dword [sm_kept], 0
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
        mov     [rbp-32], rcx
        call    mod_bind
        mov     rcx, [rbp-32]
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
        mov     [rbp-32], rcx
        call    mod_bind
        mov     rcx, [rbp-32]
        call    check_expr
.for_body:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_D]
        test    rcx, rcx
        jz      .for_end
        call    sm_loop_body
.for_end:
        mov     rcx, r12
        call    sm_scope_kept             ; before the names go
        or      eax, [sm_kept]
        mov     ecx, [rbp-72]
        mov     [sm_nlocal], r12
        test    eax, eax
        jz      .for_release
        or      ecx, 1                    ; an address was taken: keep the slots
        mov     [sm_kept], ecx
        jmp     .done
.for_release:
        mov     [sm_kept], ecx
        mov     rax, [rbp-64]
        mov     [sm_nslot], rax
        jmp     .done
.st_break:
        cmp     dword [sm_incase], 0
        je      .st_cont
        lea     rcx, [rel t_case_break]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_BREAK
        call    err_node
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
; `for each`: an ordinary loop is put in its place, so that later passes see nothing new.
; Its own variables have names that no source can contain: _@0, _@1, ...
; ---------------------------------------------------------------------------
%define EACH_NAME   24          ; room for such a name

; each_node(ecx = kind, rdx = the node whose position it gets) -> rax
each_node:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], rdx
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     rcx, [ast_all]
        mov     [rax+NA_ALL], rcx
        mov     [ast_all], rax
        mov     ecx, [rbp-8]
        mov     [rax+NA_KIND], ecx
        mov     rdx, [rbp-16]
        mov     ecx, [rdx+NA_LINE]
        mov     [rax+NA_LINE], ecx
        mov     ecx, [rdx+NA_COL]
        mov     [rax+NA_COL], ecx
        mov     ecx, [rdx+NA_SPAN]
        mov     [rax+NA_SPAN], ecx
        leave
        ret

; each_var(rcx = declaration, rdx = node for the position) -> rax = a use of it
each_var:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     ecx, N_IDENT
        call    each_node
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+NA_A]
        mov     [rax+NA_A], rdx
        mov     rdx, [rcx+NA_B]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+NA_LEN]
        mov     [rax+NA_LEN], edx
        leave
        ret

; each_decl(rcx = its value, rdx = node for the position, r8d = flags) -> rax = a new Int
; variable in front of the loop
each_decl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], r8
        mov     ecx, N_VARDECL
        call    each_node
        mov     [rbp-24], rax
        mov     rcx, [rbp-8]
        mov     [rax+NA_C], rcx
        mov     ecx, [rbp-16]
        mov     [rax+NA_FLAGS], ecx
        mov     dword [rax+NA_TTYPE], TY_INT
        mov     ecx, TK_SIZE + EACH_NAME
        call    arena_alloc
        mov     r9, [rbp-24]
        mov     [r9+NA_A], rax
        mov     dword [rax+TK_TYPE], TT_IDENT
        ; the digits are written from the end
        lea     r8, [rax+TK_SIZE+EACH_NAME]
        mov     [rbp-32], r8
        mov     r10, rax
        mov     eax, [each_count]
        inc     dword [each_count]
        mov     ecx, 10
.digit:
        xor     edx, edx
        div     ecx
        add     edx, '0'
        dec     r8
        mov     [r8], dl
        test    eax, eax
        jnz     .digit
        sub     r8, 2
        mov     word [r8], '_@'
        mov     [r10+TK_PTR], r8
        mov     [r9+NA_B], r8
        mov     rax, [rbp-32]
        sub     rax, r8
        mov     [r10+TK_LEN], eax
        mov     [r9+NA_LEN], eax
        mov     rcx, r9
        call    each_add
        mov     rax, [rbp-24]
        leave
        ret

; each_add(rcx = statement): behind the others
each_add:
        cmp     qword [each_first], 0
        jne     .behind
        mov     [each_first], rcx
        jmp     .last
.behind:
        mov     rax, [each_last]
        mov     [rax+NA_NEXT], rcx
.last:
        mov     [each_last], rcx
        ret

; each_keep(rcx = expression) -> rax = a use of a variable that has its value
each_keep:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rdx, rcx
        mov     r8d, FL_LET | FL_EACH
        call    each_decl
        mov     rcx, rax
        mov     rdx, [rbp-8]
        call    each_var
        leave
        ret

; each_call(ecx = TF_*, rdx = node for the position, r8, r9 = arguments, r9 may be 0)
each_call:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], r8
        mov     [rbp-24], r9
        mov     ecx, N_CALL
        call    each_node
        mov     rcx, rax
        mov     edx, [rbp-8]
        mov     r8, [rbp-16]
        mov     r9, [rbp-24]
        call    sm_text_call
        mov     rcx, [rax+NA_A]
        test    rcx, rcx
        jz      .out
        or      dword [rcx+NA_FLAGS], FL_BOUND  ; no name of the module
.out:
        leave
        ret

; each_place(rcx = place): which place is meant does not change while the loop runs, so its
; indices and pointers are found once
each_place:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_DEREF
        je      .deref
        cmp     eax, N_INDEX
        je      .base
        cmp     eax, N_MEMBER
        jne     .out
.base:
        mov     rcx, [rcx+NA_A]
        call    each_place
        mov     rcx, [rbp-8]
        cmp     dword [rcx+NA_KIND], N_INDEX
        jne     .out
        mov     rcx, [rcx+NA_B]
        cmp     dword [rcx+NA_KIND], N_INTLIT
        je      .out
        cmp     dword [rcx+NA_KIND], N_UNOP
        jne     .index
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_KIND], N_INTLIT
        je      .out
.index:
        call    each_keep
        mov     rcx, [rbp-8]
        mov     [rcx+NA_B], rax
        jmp     .out
.deref:
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_NULL
        je      .out
        call    each_keep
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
.out:
        leave
        ret

; each_block(rcx = statement, rdx = loop): the statement becomes the block of the
; declarations and the loop, and is checked
each_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, rdx
        call    each_add
        mov     rcx, [rbp-8]
        mov     dword [rcx+NA_KIND], N_BLOCK
        mov     rax, [each_first]
        mov     [rcx+NA_A], rax
        xor     eax, eax
        mov     [rcx+NA_B], rax
        mov     [rcx+NA_C], rax
        mov     [rcx+NA_D], rax
        call    check_stmt
        leave
        ret

; check_each(rcx = N_FOR as parse_each made it)
check_each:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], r14
        mov     [rbp-40], r15
        mov     rbx, rcx
        mov     r12, [rbx+NA_A]           ; the variable
        mov     r13, [rbx+NA_B]           ; the values
        mov     r14, [rbx+NA_C]           ; the position, or 0
        mov     qword [each_first], 0
        mov     qword [at_len], 0
        test    dword [r12+NA_FLAGS], FL_FOUND
        jnz     .found
        mov     rcx, [rbx+NA_D]
        test    rcx, rcx
        jz      .body_ok
        cmp     dword [rcx+NA_KIND], N_VARDECL
        jne     .body_ok
        lea     rcx, [rel t_body_decl]
        call    tail_str
        mov     rcx, [rbx+NA_D]
        mov     edx, E_SYNTAX
        call    err_node
.body_ok:
        or      dword [r12+NA_FLAGS], FL_FOUND
        mov     rcx, r13
        call    mod_bind
        mov     rcx, r13
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_IDENT
        je      .place
        cmp     dword [rax+NA_KIND], N_DEREF
        je      .place
        mov     rcx, r13
        call    each_keep
        mov     r13, rax
        jmp     .outer
.place:
        mov     rcx, r13
        call    each_place
        cmp     qword [each_first], 0
        je      .found
.outer:
        mov     ecx, N_FOR
        mov     rdx, rbx
        call    each_node
        mov     [rax+NA_A], r12
        mov     [rax+NA_B], r13
        mov     [rax+NA_C], r14
        mov     rcx, [rbx+NA_D]
        mov     [rax+NA_D], rcx
        mov     rcx, rbx
        mov     rdx, rax
        call    each_block
        jmp     .out
.found:
        mov     rcx, r13
        call    check_expr
        mov     r15d, eax
        cmp     eax, TY_ERROR
        je      .loop
        cmp     eax, TY_STRING
        je      .text
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .loop
        mov     ecx, r15d
        lea     rdx, [t_at]
        mov     r8d, 2
        mov     r9d, 2
        call    sm_at_method
        test    rax, rax
        jz      .no_list
        mov     ecx, r15d
        lea     rdx, [t_len]
        mov     r8d, 3
        mov     r9d, 1
        call    sm_at_method
        test    rax, rax
        jz      .no_list
        ; the body may change how many there are, so each round asks
        mov     rax, [sm_mtok]
        mov     [at_len], rax
        mov     ecx, r15d
        call    ty_kind
        cmp     eax, TY_PTR
        je      .list_kept
        mov     ecx, N_ADDR
        mov     rdx, r13
        call    each_node
        mov     [rax+NA_A], r13
        mov     r13, rax
.list_kept:
        mov     rcx, r13
        call    each_keep
        mov     r13, rax
        jmp     .loop
.no_list:
        lea     rcx, [rel t_each_of]
        call    tail_str
        mov     rcx, r13
        mov     edx, E_NOTAGG
        call    err_node
        mov     r15d, TY_ERROR
        jmp     .loop
.text:
        mov     rcx, r12
        mov     edx, TF_LEN
        call    sm_text_fn
        test    rax, rax
        jz      .text_full
        mov     rcx, r12
        mov     edx, TF_AT
        call    sm_text_fn
        test    rax, rax
        jnz     .loop
.text_full:
        mov     r15d, TY_ERROR
.loop:
        ; Int k = 0; for (; k < count; k++) { let x = e[k]; Int i = k; body }
        mov     ecx, N_FOR
        mov     rdx, rbx
        call    each_node
        mov     [rbp-48], rax
        cmp     r15d, TY_ERROR
        jne     .build
        test    dword [r12+NA_FLAGS], FL_LET
        jz      .body
        mov     dword [r12+NA_TTYPE], TY_ERROR
        mov     dword [r12+NA_FLAGS], FL_EACH
        jmp     .body
.build:
        cmp     r15d, TY_STRING
        je      .length
        cmp     qword [at_len], 0
        je      .fixed
        mov     rcx, r13
        mov     rdx, r12
        call    each_var
        mov     rcx, r12
        mov     rdx, [at_len]
        mov     r8, rax
        call    sm_at_call
        mov     [rbp-56], rax
        jmp     .counter
.fixed:
        mov     ecx, N_INTLIT
        mov     rdx, r12
        call    each_node
        mov     [rbp-56], rax             ; how many there are
        mov     dword [rax+NA_TTYPE], TY_INT
        mov     ecx, r15d
        call    ty_len
        mov     rcx, [rbp-56]
        mov     [rcx+NA_A], rax
        jmp     .counter
.length:
        ; the text of a variable is kept, the body may change it
        cmp     dword [r13+NA_KIND], N_IDENT
        jne     .keep
        mov     rax, [r13+NA_B]
        cmp     word [rax], '_@'
        je      .kept
.keep:
        mov     rcx, r13
        call    each_keep
        mov     r13, rax
.kept:
        mov     rcx, r13
        mov     rdx, r12
        call    each_var
        mov     ecx, TF_LEN
        mov     rdx, r12
        mov     r8, rax
        xor     r9d, r9d
        call    each_call
        mov     rcx, rax
        mov     rdx, r12
        xor     r8d, r8d
        call    each_decl
        mov     rcx, rax
        mov     rdx, r12
        call    each_var
        mov     [rbp-56], rax
.counter:
        mov     ecx, N_INTLIT
        mov     rdx, r12
        call    each_node
        mov     dword [rax+NA_TTYPE], TY_INT
        mov     rcx, rax
        mov     rdx, r12
        xor     r8d, r8d
        call    each_decl
        mov     [rbp-64], rax             ; k
        mov     rcx, rax
        mov     rdx, r12
        call    each_var
        cmp     r15d, TY_STRING
        je      .char
        mov     [rbp-72], rax
        mov     ecx, N_INDEX
        mov     rdx, r12
        call    each_node
        mov     [rax+NA_A], r13
        mov     rcx, [rbp-72]
        mov     [rax+NA_B], rcx
        jmp     .value
.char:
        mov     ecx, TF_AT
        mov     rdx, r12
        mov     r8, r13
        mov     r9, rax
        call    each_call
.value:
        mov     [r12+NA_C], rax
        test    r14, r14
        jz      .cond
        mov     rcx, [rbp-64]
        mov     rdx, r14
        call    each_var
        mov     [r14+NA_C], rax
.cond:
        mov     ecx, N_BINOP
        mov     rdx, r12
        call    each_node
        mov     dword [rax+NA_OP], TT_LT
        mov     rcx, [rbp-56]
        mov     [rax+NA_B], rcx
        mov     rcx, [rbp-48]
        mov     [rcx+NA_B], rax
        mov     [rbp-72], rax
        mov     rcx, [rbp-64]
        mov     rdx, r12
        call    each_var
        mov     rcx, [rbp-72]
        mov     [rcx+NA_A], rax
        mov     ecx, N_INCDEC
        mov     rdx, r12
        call    each_node
        mov     dword [rax+NA_OP], TT_PLUSPLUS
        mov     dword [rax+NA_FLAGS], FL_POSTFIX
        mov     rcx, [rbp-48]
        mov     [rcx+NA_C], rax
        mov     [rbp-72], rax
        mov     rcx, [rbp-64]
        mov     rdx, r12
        call    each_var
        mov     rcx, [rbp-72]
        mov     [rcx+NA_A], rax
.body:
        mov     ecx, N_BLOCK
        mov     rdx, rbx
        call    each_node
        mov     [rax+NA_A], r12
        mov     rcx, [rbp-48]
        mov     [rcx+NA_D], rax
        mov     rax, r12
        test    r14, r14
        jz      .link
        mov     [rax+NA_NEXT], r14
        mov     rax, r14
.link:
        mov     rcx, [rbx+NA_D]
        mov     [rax+NA_NEXT], rcx
        mov     rcx, rbx
        mov     rdx, [rbp-48]
        call    each_block
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        mov     r14, [rbp-32]
        mov     r15, [rbp-40]
        leave
        ret

; ---------------------------------------------------------------------------
; `switch`: becomes `{ let s = value; if (s == 1 || s == 2) ... else ... }`
; ---------------------------------------------------------------------------

; case_const(rcx = checked value) -> eax = 1 when a case can have it
case_const:
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .yes
        cmp     eax, N_CHARLIT
        je      .yes
        cmp     eax, N_STRLIT
        je      .yes
        cmp     eax, N_IDENT
        je      .name
        cmp     eax, N_UNOP
        jne     .no
        cmp     dword [rcx+NA_OP], TT_MINUS
        jne     .no
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_INTLIT
        jne     .no
.yes:
        mov     eax, 1
        ret
.name:
        test    dword [rcx+NA_FLAGS], FL_CONST
        jnz     .yes
.no:
        xor     eax, eax
        ret

; case_number(rcx = Int or Char value, no name) -> rax
case_number:
        mov     rax, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_UNOP
        jne     .r
        mov     rax, [rax+NA_A]
        neg     rax
.r:
        ret

; case_same(rcx, rdx = values) -> eax
case_same:
        push    rbx
        push    rsi
        sub     rsp, 40
        mov     rbx, rcx
        mov     rsi, rdx
        mov     eax, [rbx+NA_KIND]
        mov     edx, [rsi+NA_KIND]
        mov     rcx, [rbx+NA_B]
        cmp     eax, N_IDENT
        je      .name
        cmp     edx, N_IDENT
        je      .no
        mov     rcx, [rbx+NA_A]
        cmp     eax, N_STRLIT
        je      .text
        mov     rcx, rbx
        call    case_number
        mov     rbx, rax
        mov     rcx, rsi
        call    case_number
        cmp     rax, rbx
        jne     .no
.yes:
        mov     eax, 1
        jmp     .out
.name:
        cmp     edx, N_IDENT
        jne     .no
        mov     rdx, [rsi+NA_B]
        jmp     .compare
.text:
        cmp     edx, N_STRLIT
        jne     .no
        mov     rdx, [rsi+NA_A]
.compare:
        mov     r8d, [rbx+NA_LEN]
        cmp     r8d, [rsi+NA_LEN]
        jne     .no
        test    r8d, r8d
        jz      .yes
        call    mem_eq
        jmp     .out
.no:
        xor     eax, eax
.out:
        add     rsp, 40
        pop     rsi
        pop     rbx
        ret

; check_case(rcx = value of a case, edx = type of the switch) -> eax = 1 when it is good
check_case:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     rbx, rcx
        mov     [rbp-24], edx
        cmp     dword [rbx+NA_KIND], N_IDENT
        jne     .bind
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_ENUM
        jne     .bind
        mov     ecx, [rbp-24]             ; `case Red:`
        call    ty_sid
        mov     ecx, eax
        mov     rdx, [rbx+NA_B]
        mov     r8d, [rbx+NA_LEN]
        call    sm_field_lookup
        test    rax, rax
        jz      .bind
        mov     rcx, rbx
        mov     rdx, rax
        call    sm_be_variant
        jmp     .bound
.bind:
        mov     rcx, rbx
        call    mod_bind
.bound:
        mov     rcx, rbx
        call    check_expr
        mov     [rbp-28], eax
        cmp     eax, TY_ERROR
        je      .no
        mov     ecx, [rbp-24]
        cmp     ecx, TY_ERROR
        je      .no
        cmp     eax, ecx
        je      .typed
        mov     edx, eax
        call    tail_type
        mov     ecx, [rbp-24]
        mov     edx, [rbp-28]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        jmp     .report
.typed:
        mov     rcx, rbx
        call    case_const
        lea     rcx, [rel t_case_const]
        test    eax, eax
        jz      .wrong
        xor     r12d, r12d
.seen:
        cmp     r12, [case_n]
        jae     .new
        lea     rax, [rel case_seen]
        mov     rcx, [rax+r12*8]
        mov     rdx, rbx
        call    case_same
        inc     r12
        test    eax, eax
        jz      .seen
        lea     rcx, [rel t_case_twice]
.wrong:
        call    tail_str
        mov     edx, E_SWITCH
.report:
        mov     rcx, rbx
        call    err_node
.no:
        xor     eax, eax
        jmp     .out
.new:
        cmp     r12, 1024
        jae     .good
        lea     rax, [rel case_seen]
        mov     [rax+r12*8], rbx
        inc     qword [case_n]
.good:
        mov     eax, 1
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; all_cases(rcx = N_SWITCH without `default`, edx = type of the enum) -> eax = 1, or 0 when
; it reported values without a case
all_cases:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        mov     dword [rbp-36], 0         ; how many are missing
        mov     ecx, edx
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     r12d, [rax+28]
        mov     ecx, [rax+24]
        call    sm_field_at
        mov     rbx, rax
        call    b2_reset
        lea     rcx, [rel t_case_missing]
        call    b2_cstr
.value:
        test    r12d, r12d
        jz      .values_done
        xor     r13d, r13d
.seen:
        cmp     r13, [case_n]
        jae     .missing
        lea     rax, [rel case_seen]
        mov     rcx, [rax+r13*8]
        inc     r13
        cmp     dword [rcx+NA_KIND], N_IDENT
        je      .seen
        call    case_number
        cmp     rax, [rbx+24]
        jne     .seen
        jmp     .next
.missing:
        inc     dword [rbp-36]
        cmp     dword [rbp-36], 4
        ja      .next
        cmp     dword [rbp-36], 1
        je      .name
        lea     rcx, [rel t_comma]
        call    b2_cstr
        cmp     dword [rbp-36], 4
        jne     .name
        lea     rcx, [rel t_dots]
        call    b2_cstr
        jmp     .next
.name:
        mov     rcx, [rbx]
        mov     rdx, [rbx+8]
        call    b2_puts
.next:
        add     rbx, FLD_SIZE
        dec     r12d
        jmp     .value
.values_done:
        mov     eax, 1
        cmp     dword [rbp-36], 0
        je      .out
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    diag_set_tail
        mov     rcx, [rbp-32]
        mov     edx, E_SWITCH
        call    err_node
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; check_switch(rcx = N_SWITCH) -- first with the value itself, then, as the statement
; behind the declaration of a variable that has it (NA_D = 1), with a use of that variable
check_switch:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 144
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], r14
        mov     [rbp-40], r15
        mov     rbx, rcx
        cmp     dword [rbx+NA_D], 0
        jne     .second
        mov     qword [each_first], 0
        mov     rcx, [rbx+NA_A]
        call    mod_bind
        mov     rcx, [rbx+NA_A]
        call    each_keep
        mov     [rbx+NA_A], rax
        mov     ecx, N_SWITCH
        mov     rdx, rbx
        call    each_node
        mov     rcx, [rbx+NA_A]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbx+NA_B]
        mov     [rax+NA_B], rcx
        mov     qword [rax+NA_D], 1
        mov     rcx, rbx
        mov     rdx, rax
        call    each_block
        jmp     .out
.second:
        mov     rcx, [rbx+NA_A]
        call    check_expr
        mov     [rbp-48], eax
        mov     dword [rbp-52], 0         ; is everything right?
        cmp     eax, TY_ERROR
        je      .typed
        mov     dword [rbp-52], 1
        cmp     eax, TY_INT
        je      .typed
        cmp     eax, TY_CHAR
        je      .typed
        cmp     eax, TY_STRING
        je      .typed
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_ENUM
        je      .typed
        lea     rcx, [rel t_switch_of]
        call    tail_str
        mov     rcx, [rbx+NA_A]
        mov     edx, E_SWITCH
        call    err_node
        mov     dword [rbp-48], TY_ERROR
        mov     dword [rbp-52], 0
.typed:
        mov     qword [case_n], 0
        mov     qword [rbp-64], 0         ; the block of `default`
        mov     qword [rbp-72], 0         ; the first and the last N_IF
        mov     qword [rbp-80], 0
        mov     r12, [rbx+NA_B]
.case:
        test    r12, r12
        jz      .cases_done
        mov     qword [rbp-88], 0         ; its condition
        mov     r13, [r12+NA_A]
.value:
        test    r13, r13
        jz      .values_done
        mov     r14, [r13+NA_NEXT]
        mov     qword [r13+NA_NEXT], 0
        mov     rcx, r13
        mov     edx, [rbp-48]
        call    check_case
        test    eax, eax
        jnz     .value_ok
        mov     dword [rbp-52], 0
.value_ok:
        mov     ecx, N_BINOP
        mov     rdx, r13
        call    each_node
        mov     r15, rax
        mov     dword [r15+NA_OP], TT_EQ
        mov     [r15+NA_B], r13
        mov     rcx, [rbx+NA_A]
        mov     rdx, r13
        call    each_var
        mov     [r15+NA_A], rax
        cmp     qword [rbp-88], 0
        je      .value_next
        mov     ecx, N_BINOP
        mov     rdx, r13
        call    each_node
        mov     dword [rax+NA_OP], TT_OROR
        mov     rcx, [rbp-88]
        mov     [rax+NA_A], rcx
        mov     [rax+NA_B], r15
        mov     r15, rax
.value_next:
        mov     [rbp-88], r15
        mov     r13, r14
        jmp     .value
.values_done:
        mov     r13, [r12+NA_B]
        cmp     dword [r12+NA_D], 0
        je      .branch
        mov     [rbp-64], r13
        jmp     .case_next
.branch:
        mov     ecx, N_IF
        mov     rdx, r12
        call    each_node
        mov     rcx, [rbp-88]
        mov     [rax+NA_A], rcx
        mov     [rax+NA_B], r13
        mov     qword [rax+NA_D], IF_CASE | IF_WRONG
        mov     rcx, [rbp-80]
        mov     [rbp-80], rax
        test    rcx, rcx
        jz      .first
        mov     [rcx+NA_C], rax
        jmp     .case_next
.first:
        mov     [rbp-72], rax
.case_next:
        mov     r12, [r12+NA_NEXT]
        jmp     .case
.cases_done:
        cmp     qword [rbp-64], 0
        jne     .complete
        ; after an error nobody wants to hear of a missing return as well
        cmp     dword [rbp-52], 0
        je      .last
        mov     ecx, [rbp-48]
        call    ty_kind
        cmp     eax, TY_ENUM
        jne     .complete
        mov     rcx, rbx
        mov     edx, [rbp-48]
        call    all_cases
.last:
        mov     rcx, [rbp-80]
        test    rcx, rcx
        jz      .complete
        or      dword [rcx+NA_D], IF_LAST
.complete:
        mov     rax, [rbp-72]
        cmp     dword [rbp-52], 0
        je      .flags_done
.flags:
        test    rax, rax
        jz      .flags_done
        and     dword [rax+NA_D], ~IF_WRONG
        mov     rax, [rax+NA_C]
        jmp     .flags
.flags_done:
        mov     rdx, [rbp-64]
        mov     rcx, [rbp-80]
        test    rcx, rcx
        jz      .no_branch
        mov     [rcx+NA_C], rdx
        mov     rdx, [rbp-72]
.no_branch:
        mov     dword [rbx+NA_KIND], N_BLOCK
        mov     [rbx+NA_A], rdx
        xor     eax, eax
        mov     [rbx+NA_B], rax
        mov     [rbx+NA_C], rax
        mov     [rbx+NA_D], rax
        mov     eax, [sm_incase]
        mov     [rbp-56], eax
        mov     dword [sm_incase], 1
        mov     rcx, rbx
        call    check_stmt
        mov     eax, [rbp-56]
        mov     [sm_incase], eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        mov     r14, [rbp-32]
        mov     r15, [rbp-40]
        leave
        ret

; sm_loop_body(rcx = body of a loop)
sm_loop_body:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     eax, [sm_incase]
        mov     [rbp-8], eax
        mov     dword [sm_incase], 0
        inc     dword [sm_loopdepth]
        call    sm_check_body
        dec     dword [sm_loopdepth]
        mov     eax, [rbp-8]
        mov     [sm_incase], eax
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
        call    mod_bind
        mov     rcx, [rbp-8]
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
        mov     rax, [sm_nslot]
        mov     [rbp-72], rax             ; nslot to keep when the declaration ends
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
        test    dword [r12+NA_FLAGS], FL_LET
        jnz     .let
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_size
        test    eax, eax
        jz      .size_fits
        mov     dword [r12+NA_TTYPE], TY_ERROR  ; no follow-on frame error
.size_fits:
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_pointee
        mov     rcx, r12
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_value_type
        test    eax, eax
        jz      .no_any
        mov     rdi, [rbp-40]
        jmp     .done
.no_any:
        ; reserve the variable first, so the call blocks of its initialiser lie
        ; above it and can be released when the declaration ends
        mov     ecx, [r12+NA_TTYPE]
        call    ty_size
        call    sm_slot_bytes
        mov     [rbp-64], eax             ; the variable's slot
        mov     rax, [sm_nslot]
        mov     [rbp-72], rax             ; nslot to keep after the declaration
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .register
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .has_init
        mov     rcx, [r12+NA_C]           ; a call result or `[a, b]` initialises an array
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .has_init
        cmp     dword [rcx+NA_KIND], N_ARRAY
        je      .has_init
        test    dword [r12+NA_FLAGS], FL_EACH
        jnz     .has_init
        lea     rcx, [rel t_arr_init]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        jmp     .register
; the type comes from the value, so the value is checked first and the variable lies
; behind its call blocks
.let:
        test    dword [r12+NA_FLAGS], FL_EACH
        jnz     .let_bound
        mov     rcx, [r12+NA_C]
        call    mod_bind
.let_bound:
        mov     rcx, [r12+NA_C]
        call    check_expr
        mov     [r12+NA_TTYPE], eax
        cmp     eax, TY_ERROR
        je      .let_slot
        cmp     eax, TY_NULL
        je      .let_null
        cmp     eax, TY_VOID
        je      .let_void
        mov     ecx, eax
        call    sm_is_agg
        test    eax, eax
        jz      .let_slot
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        mov     rcx, [r12+NA_C]
        cmp     eax, TY_ARRAY
        jne     .let_place
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .let_place
        cmp     dword [rcx+NA_KIND], N_ARRAY
        je      .let_place
        test    dword [r12+NA_FLAGS], FL_EACH
        jnz     .let_place
        lea     rcx, [rel t_arr_init]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        jmp     .let_slot
.let_place:
        call    sm_require_place
        jmp     .let_slot
.let_null:
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     rcx, [r12+NA_C]
        mov     edx, E_NULL
        call    err_node
        mov     dword [r12+NA_TTYPE], TY_ERROR
        jmp     .let_slot
.let_void:
        mov     rcx, r12
        mov     edx, eax
        call    sm_check_value_type
        mov     dword [r12+NA_TTYPE], TY_ERROR
.let_slot:
        mov     ecx, [r12+NA_TTYPE]
        call    ty_size
        call    sm_slot_bytes
        mov     [rbp-64], eax
        mov     rax, [sm_nslot]
        mov     [rbp-72], rax
        jmp     .register
.has_init:
        test    dword [r12+NA_FLAGS], FL_EACH
        jnz     .init_bound
        mov     rcx, [r12+NA_C]
        call    mod_bind
.init_bound:
        mov     rcx, [r12+NA_C]
        mov     edx, [r12+NA_TTYPE]
        call    sm_check_as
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
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbp-32]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        mov     rcx, [r12+NA_C]           ; report at the initialiser, not the name
        call    err_node
        mov     rdi, [rbp-40]
.register:
        mov     rax, [sm_nlocal]
        cmp     rax, MAX_VARS
        jb      .room
        lea     rcx, [rel t_nvars]        ; never drop a variable silently
        call    tail_str
        mov     rcx, r12
        mov     edx, E_FRAME
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.room:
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
        mov     dword [r12+NA_TTYPE], TY_ERROR
        mov     rdi, [rbp-40]
.type_ok:
        mov     eax, [r12+NA_TTYPE]
        mov     [rdi+L_TYPE], eax
        mov     eax, [rbp-64]
        mov     [rdi+L_SLOT], eax
        mov     eax, [r12+NA_FLAGS]
        mov     [rdi+L_FLAGS], eax
        mov     [rdi+L_NODE], r12
        mov     dword [rdi+L_USED], 0
        mov     dword [rdi+L_ADDR], 0
        mov     eax, [rdi+L_SLOT]
        mov     [r12+NA_SLOT], eax
        mov     rcx, r12
        call    sm_new_vid
        mov     rdi, [rbp-40]
        mov     [rdi+L_VID], eax
        mov     [r12+NA_VID], eax
        cmp     qword [rbp-72], FRAME_LOCAL_MAX
        jbe     .frame_ok
        lea     rcx, [rel t_frame]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_FRAME
        call    err_node
        mov     qword [rbp-72], 8         ; once is enough: count anew
        mov     rdi, [rbp-40]
.frame_ok:
        inc     qword [sm_nlocal]
        call    sm_track_max
.done:
        mov     rax, [rbp-72]             ; release the initialiser's call blocks
        mov     [sm_nslot], rax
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
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        ; a type naming something undeclared is already an error (E0111):
        ; comparing against it would only add follow-on mismatches
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jnz     .yes_framed
        mov     ecx, [rbp-16]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jnz     .yes_framed
        mov     ecx, [rbp-8]
        ; two struct types are compatible when they describe the same struct,
        ; even though each mention of the name has its own type index
        cmp     ecx, TY_FLOAT
        jne     .maybe_agg
        cmp     dword [rbp-16], TY_INT
        jne     .no_f
.yes_framed:
        mov     eax, 1
        leave
        ret
.maybe_agg:
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .not_ptr
        cmp     dword [rbp-16], TY_NULL
        jne     .no_f
        mov     eax, 1
        leave
        ret
.not_ptr:
        cmp     eax, TY_INT
        jne     .not_int
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, TY_ENUM
        je      .yes_framed
        jmp     .no_f
.not_int:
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
; sm_check_as(rcx = node, edx = the type wanted there) -> eax = type
;   Only `[a, b]` looks at what is wanted; whether it fits is for the caller.
; ---------------------------------------------------------------------------
sm_check_as:
        cmp     dword [rcx+NA_KIND], N_ARRAY
        jne     check_expr
        jmp     sm_array

; ---------------------------------------------------------------------------
; sm_array(rcx = N_ARRAY, edx = wanted type or 0) -> eax = T[n]
;   T is the element type wanted, else the type of the values: that of the first,
;   Float if there are Ints and Floats, a pointer if there are pointers and nulls.
;   NA_SLOT is where the backend puts the values together.
; ---------------------------------------------------------------------------
sm_array:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], rcx
        mov     [rbp-20], edx
        mov     dword [rbp-24], 0         ; T, 0 as long as it is not known
        mov     dword [rbp-28], 0         ; values
        mov     dword [rbp-32], 0         ; one of them is wrong
        test    edx, edx
        jz      .values
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .values
        mov     ecx, [rbp-20]
        call    ty_elem
        mov     [rbp-24], eax
.values:
        mov     eax, [rbp-24]
        mov     [rbp-36], eax             ; wanted
        mov     rax, [rbp-16]
        mov     rbx, [rax+NA_B]
.value:
        test    rbx, rbx
        jz      .typed
        inc     dword [rbp-28]
        mov     rcx, rbx
        mov     edx, [rbp-36]
        call    sm_check_as
        cmp     eax, TY_ERROR
        jne     .value_ok
        mov     [rbx+NA_TTYPE], eax       ; reported: it takes no part below
        mov     dword [rbp-32], 1
        jmp     .value_next
.value_ok:
        cmp     dword [rbp-36], 0
        jne     .value_next
        mov     ecx, [rbp-24]
        test    ecx, ecx
        jz      .takes
        cmp     ecx, TY_INT
        jne     .maybe_null
        cmp     eax, TY_FLOAT
        je      .takes
.maybe_null:
        cmp     ecx, TY_NULL
        jne     .value_next
        mov     [rbp-40], eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .value_next
        mov     eax, [rbp-40]
.takes:
        mov     [rbp-24], eax
.value_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .value
.typed:
        mov     eax, [rbp-24]
        test    eax, eax
        jz      .bad
        mov     rcx, [rbp-16]
        mov     rcx, [rcx+NA_B]
        cmp     eax, TY_NULL
        je      .null
        cmp     eax, TY_VOID
        je      .void
        ; ---- does every value fit?
        mov     rax, [rbp-16]
        mov     rbx, [rax+NA_B]
.fit:
        test    rbx, rbx
        jz      .fitted
        mov     edx, [rbx+NA_TTYPE]
        cmp     edx, TY_ERROR
        je      .fit_next
        mov     ecx, [rbp-24]
        call    types_assignable
        test    eax, eax
        jz      .mismatch
        mov     ecx, [rbx+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jnz     .fit_place
        cmp     dword [rbx+NA_TTYPE], TY_INT
        jne     .fit_next
        cmp     dword [rbp-24], TY_FLOAT
        jne     .fit_next
        or      dword [rbx+NA_FLAGS], FL_TOFLOAT
        jmp     .fit_next
.fit_place:
        mov     rcx, rbx
        call    sm_require_place
        jmp     .fit_next
.mismatch:
        mov     dword [rbp-32], 1
        mov     ecx, [rbp-24]
        mov     edx, [rbx+NA_TTYPE]
        call    tail_type
        mov     ecx, [rbp-24]
        mov     edx, [rbx+NA_TTYPE]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        mov     rcx, rbx
        call    err_node
.fit_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .fit
.fitted:
        cmp     dword [rbp-32], 0
        jne     .bad
        cmp     dword [rbp-28], 65536
        ja      .long
        mov     ecx, [rbp-24]
        mov     edx, [rbp-28]
        call    ty_array
        mov     [rbp-24], eax
        cmp     eax, TY_ERROR
        je      .bad
        mov     ecx, eax
        call    ty_too_big
        test    eax, eax
        jnz     .big
        mov     ecx, [rbp-24]
        call    ty_size
        call    sm_slot_bytes
        mov     rcx, [rbp-16]
        mov     [rcx+NA_SLOT], eax
        call    sm_check_frame
        mov     eax, [rbp-24]
        jmp     .out
.null:
        mov     [rbp-48], rcx
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     rcx, [rbp-48]
        mov     edx, E_NULL
        call    err_node
        jmp     .bad
.void:
        mov     edx, eax
        call    sm_check_value_type
        jmp     .bad
.long:
        lea     rcx, [rel t_many_values]
        jmp     .limit
.big:
        lea     rcx, [rel t_type_big]
.limit:
        call    tail_str
        mov     rcx, [rbp-16]
        mov     edx, E_LIMIT
        call    err_node
.bad:
        mov     eax, TY_ERROR
.out:
        mov     rcx, [rbp-16]
        mov     [rcx+NA_TTYPE], eax
        mov     rbx, [rbp-8]
        leave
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
        cmp     eax, N_ADDR
        je      .addr
        cmp     eax, N_DEREF
        je      .deref
        cmp     eax, N_NULL
        je      .lit_null
        cmp     eax, N_NEW
        je      .new
        cmp     eax, N_ARRAY
        je      .array
        mov     ecx, eax
        call    dg_ice_node
.array:
        mov     rcx, [rbp-32]
        xor     edx, edx
        call    sm_array
        jmp     .fin
.new:
        mov     rcx, [rbp-32]
        call    sm_new
        jmp     .fin
.no_node:
        xor     ecx, ecx
        call    dg_ice_node
.addr:
        mov     rcx, [rbp-32]
        call    sm_addr
        jmp     .fin
.deref:
        mov     rcx, [rbp-32]
        call    sm_deref
        jmp     .fin
.lit_null:
        mov     eax, TY_NULL
        jmp     .store_self
.lit_int:
        mov     eax, [rcx+NA_D]           ; a value of that enum
        test    eax, eax
        jnz     .store_self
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
        mov     ecx, [rax+L_VID]
        mov     [r12+NA_VID], ecx
        mov     ecx, [rax+L_FLAGS]
        and     ecx, FL_CONST | FL_BYREF
        or      [r12+NA_FLAGS], ecx
        mov     dword [rax+L_USED], 1
        mov     ecx, [rax+L_VID]
        lea     rdx, [rel sm_vused]
        mov     byte [rdx+rcx], 1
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
        mov     rcx, [rbp-40]
        mov     rdx, [rbp-48]
        call    mod_bad_name              ; already reported
        test    eax, eax
        mov     eax, TY_ERROR
        jnz     .fin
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
        cmp     dword [r12+NA_D], 0         ; a value in `${}`
        je      .bin_plain
        mov     ecx, [rbp-48]
        call    sm_has_text
        test    eax, eax
        jnz     .bin_plain
        lea     rcx, [rel t_agg_print]
        call    tail_str
        mov     rcx, [r12+NA_B]
        mov     edx, E_AGGOP
        call    err_node
        jmp     .bin_err
.bin_plain:
        mov     ecx, [rbp-40]
        call    ty_kind
        mov     [rbp-68], eax               ; left kind
        mov     ecx, [rbp-48]
        call    ty_kind
        mov     [rbp-72], eax               ; right kind
        cmp     dword [rbp-68], TY_PTR
        je      .ptr_binop
        cmp     eax, TY_PTR
        je      .ptr_binop
        cmp     dword [rbp-68], TY_NULL
        je      .ptr_binop
        cmp     eax, TY_NULL
        je      .ptr_binop
        mov     eax, [rbp-56]
        cmp     eax, TT_PLUS
        je      .plus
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
; text on one side, and on the other something that can be printed: a call
.plus:
        cmp     dword [rbp-40], TY_STRING
        je      .text
        cmp     dword [rbp-48], TY_STRING
        jne     .arith
.text:
        mov     ecx, [rbp-40]
        call    sm_has_text
        test    eax, eax
        jz      .arith
        mov     ecx, [rbp-48]
        call    sm_has_text
        test    eax, eax
        jz      .arith
        mov     rcx, [r12+NA_A]
        call    sm_as_text
        mov     [rbp-64], rax
        mov     rcx, [r12+NA_B]
        call    sm_as_text
        mov     r9, rax
        mov     r8, [rbp-64]
        mov     edx, TF_JOIN
        mov     rcx, r12
        call    sm_text_call
        mov     eax, [r12+NA_TTYPE]
        jmp     .fin
; only ==, !=, ===, !== : same pointer type, or a pointer and null
.ptr_binop:
        mov     eax, [rbp-56]
        cmp     eax, TT_EQ
        je      .ptr_eq
        cmp     eax, TT_NE
        je      .ptr_eq
        cmp     eax, TT_SEQ
        je      .ptr_eq
        cmp     eax, TT_SNE
        je      .ptr_eq
        cmp     dword [rbp-68], TY_PTR
        je      .ptr_bad_op
        cmp     dword [rbp-72], TY_PTR
        je      .ptr_bad_op
        jmp     .ptr_bad_null
.ptr_eq:
        cmp     dword [rbp-68], TY_NULL
        jne     .ptr_left
        cmp     dword [rbp-72], TY_PTR
        je      .cmp_ok
        jmp     .ptr_bad_null
.ptr_left:
        cmp     dword [rbp-72], TY_NULL
        jne     .ptr_both
        cmp     dword [rbp-68], TY_PTR
        je      .cmp_ok
        jmp     .ptr_bad_null
.ptr_both:
        mov     eax, [rbp-40]
        cmp     eax, [rbp-48]
        je      .cmp_ok
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    tail_type
        mov     edx, E_PTRTYPE
        jmp     .ptr_report
.ptr_bad_op:
        lea     rcx, [rel t_ptr_op]
        call    tail_str
        mov     edx, E_PTROP
        jmp     .ptr_report
.ptr_bad_null:
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     edx, E_NULL
.ptr_report:
        mov     rcx, [rbp-32]
        call    err_node
        jmp     .bin_err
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
        mov     eax, [rbp-56]
        cmp     eax, TT_SHL
        je      .bw_shift
        cmp     eax, TT_SHR
        jne     .bw_noshift
.bw_shift:
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_B]
        call    sm_shift_check
.bw_noshift:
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
        cmp     dword [rbp-68], TY_ENUM
        jne     .cmp_known
        mov     eax, [rbp-40]
        cmp     eax, [rbp-48]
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
.cmp_known:
        ; Bool and Char: equality with the same type only, no ordering
        cmp     dword [rbp-40], TY_BOOL
        je      .cmp_same
        cmp     dword [rbp-40], TY_CHAR
        je      .cmp_same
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
.cmp_same:
        mov     eax, [rbp-40]
        cmp     eax, [rbp-48]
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
        ; "expected Bool, found Bool" would not say what is wrong
        lea     rcx, [rel t_op_type]
        call    tail_str
        mov     edx, E_TYPE
        mov     rcx, [rbp-32]
        call    err_node
        jmp     .bin_err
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
        cmp     ecx, edx
        jne     .bbt_mismatch
        ; same type on both sides: the operator itself is the problem
        mov     ecx, [rbp-56]
        call    tail_op_undef
        jmp     .bbt_report
.bbt_mismatch:
        call    tail_type
.bbt_report:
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
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        je      .un_ptr
        cmp     eax, TY_NULL
        je      .un_null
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
.un_ptr:
        lea     rcx, [rel t_ptr_op]
        call    tail_str
        mov     edx, E_PTROP
        jmp     .un_report
.un_null:
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     edx, E_NULL
.un_report:
        mov     rcx, r12
        call    err_node
        jmp     .bin_err
.un_bad:
        mov     ecx, [r12+NA_OP]
        mov     edx, [rbp-40]
        call    tail_op_undef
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
        cmp     eax, TY_ERROR             ; already reported
        je      .as_value
        mov     rcx, [r12+NA_A]
        call    sm_check_writable
.as_value:
        mov     rcx, [r12+NA_B]
        mov     edx, [rbp-40]
        call    sm_check_as
        mov     [rbp-48], eax
        cmp     dword [rbp-40], TY_ERROR
        je      .as_err
        cmp     dword [rbp-48], TY_ERROR
        je      .as_err
        cmp     dword [r12+NA_OP], TT_ASSIGN
        je      .as_compat
        ; no compound operator involves a pointer or null
        mov     ecx, [rbp-40]
        call    ty_kind
        cmp     eax, TY_PTR
        je      .as_ptr_op
        mov     ecx, [rbp-48]
        call    ty_kind
        cmp     eax, TY_PTR
        je      .as_ptr_op
        cmp     eax, TY_NULL
        jne     .as_compat
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     rcx, [r12+NA_B]
        mov     edx, E_NULL
        call    err_node
        jmp     .as_err
.as_ptr_op:
        lea     rcx, [rel t_ptr_op]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_PTROP
        call    err_node
        jmp     .as_err
.as_compat:
        cmp     dword [r12+NA_OP], TT_PLUSEQ
        jne     .as_plain
        cmp     dword [rbp-40], TY_STRING
        jne     .as_plain
        mov     ecx, [rbp-48]
        call    sm_has_text
        test    eax, eax
        jz      .as_plain
        ; it becomes `target = target + value`, or a call where finding the target twice
        ; would do something twice
        mov     rcx, [r12+NA_A]
        call    sm_has_effects
        test    eax, eax
        jz      .as_text
        mov     rcx, [r12+NA_B]
        call    sm_as_text
        mov     [rbp-64], rax
        mov     rcx, [r12+NA_A]
        mov     edx, TY_STRING
        mov     r8, r12
        call    sm_self
        mov     rcx, r12
        mov     edx, TF_APPEND_TO
        mov     r8, [rbp-64]
        mov     r9, rax
        call    sm_text_call
        cmp     dword [r12+NA_TTYPE], TY_ERROR
        je      .as_err
        jmp     .as_done
.as_text:
        mov     rcx, [r12+NA_B]
        call    sm_as_text
        mov     [rbp-64], rax
        mov     rcx, [r12+NA_B]
        call    sm_node_at
        mov     rcx, rax
        mov     edx, TF_APPEND
        mov     r8, [rbp-64]
        mov     r9, [r12+NA_A]
        call    sm_text_call
        mov     [r12+NA_B], rax
        mov     dword [r12+NA_OP], TT_ASSIGN
        mov     ecx, [rax+NA_TTYPE]
        cmp     ecx, TY_ERROR
        je      .as_err
        jmp     .as_done
.as_plain:
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    types_assignable
        test    eax, eax
        jnz     .as_typed
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    tail_type
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        mov     rcx, [r12+NA_B]           ; underline the offending value
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .as_err
.as_typed:
        mov     ecx, [rbp-40]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .as_not_array
        ; only `target = call()` or `target = [a, b]` assigns a whole array
        cmp     dword [r12+NA_OP], TT_ASSIGN
        jne     .as_arr_bad
        mov     rax, [r12+NA_B]
        cmp     dword [rax+NA_KIND], N_CALL
        je      .as_not_array
        cmp     dword [rax+NA_KIND], N_ARRAY
        je      .as_not_array
.as_arr_bad:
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
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_SHLEQ
        je      .as_shift
        cmp     eax, TT_SHREQ
        jne     .as_noshift
.as_shift:
        mov     rcx, [r12+NA_B]
        call    sm_shift_check
.as_noshift:
        mov     ecx, [rbp-48]
        call    sm_is_agg
        test    eax, eax
        jz      .as_done
        mov     rcx, [r12+NA_B]
        call    sm_require_place
        mov     rcx, r12
        call    sm_snapshot_block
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
        cmp     eax, TY_ERROR              ; already reported
        je      .bin_err
        mov     rcx, [r12+NA_A]
        call    sm_check_writable
        mov     eax, [rbp-40]
        cmp     eax, TY_INT
        je      .inc_ok
        cmp     eax, TY_FLOAT
        je      .inc_ok
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .inc_not_ptr
        lea     rcx, [rel t_ptr_op]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_PTROP
        call    err_node
        jmp     .bin_err
.inc_not_ptr:
        mov     eax, [rbp-40]
        jmp     .inc_bad
.inc_ok:
        mov     ecx, eax
        mov     [r12+NA_TTYPE], ecx
        jmp     .fin
.inc_bad:
        mov     edx, eax
        mov     ecx, [r12+NA_OP]
        call    tail_op_undef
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
        mov     [rbp-40], rcx
        mov     [rbp-48], rdx
        call    sm_lookup_fn
        test    rax, rax
        jz      .call_undef
        mov     rcx, [rax+F_NODE]
        test    dword [rcx+NA_FLAGS], FL_GENERIC
        jz      .call_known
        ; a generic without its types; in one they may not be known
        mov     rdx, [r12+NA_A]
        test    dword [rdx+NA_FLAGS], FL_BOUND
        jz      .call_generic
        cmp     dword [dg_base], 0
        jne     .call_known
.call_generic:
        lea     rcx, [rel t_no_types]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_GENERIC
        call    err_node
        jmp     .err
.call_known:
        mov     [r12+NA_E], rax
        or      dword [rcx+NA_FLAGS], FL_USED
        ; each nested call holds four of codegen's temporaries
        inc     qword [sm_calldepth]
        cmp     qword [sm_calldepth], MAX_CALL_NEST + 1
        jne     .depth_ok
        lea     rcx, [rel t_call_deep]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        mov     rax, [r12+NA_E]
.depth_ok:
        mov     ecx, [rax+F_RET]
        mov     [r12+NA_TTYPE], ecx
        xor     r8d, r8d
        call    ty_has_unknown            ; reported at the function
        test    eax, eax
        jz      .ret_known
        mov     dword [r12+NA_TTYPE], TY_ERROR
.ret_known:
        mov     rbx, [r12+NA_B]
        xor     r13d, r13d
.argc:
        test    rbx, rbx
        jz      .argc_done
        xor     edx, edx                  ; the type wanted
        mov     rax, [r12+NA_E]
        cmp     r13d, [rax+F_NPARAM]
        jae     .argc_check
        cmp     r13d, MAX_PARAMS
        jae     .argc_check
        mov     edx, [rax+F_PTYPES+r13*4]
.argc_check:
        test    r13d, r13d
        jnz     .argc_unseen
        test    dword [r12+NA_FLAGS], FL_METHOD
        jz      .argc_unseen
        mov     eax, [rbx+NA_TTYPE]       ; the value in front of the dot
        jmp     .argc_type
.argc_unseen:
        mov     rcx, rbx
        call    sm_check_as
.argc_type:
        mov     [rbp-40], eax
        mov     rdx, [r12+NA_E]
        cmp     r13d, [rdx+F_NPARAM]
        jae     .argc_next
        ; a declaration with more was already rejected with E0200: never read
        ; past the recorded slots
        cmp     r13d, MAX_PARAMS
        jae     .argc_next
        mov     ecx, [rdx+F_PTYPES+r13*4]
        mov     edx, [rbp-40]
        call    types_assignable
        test    eax, eax
        jz      .argc_bad
        ; a struct or array argument is copied from its address
        mov     ecx, [rbp-40]
        call    sm_is_agg
        test    eax, eax
        jz      .argc_scalar
        mov     rcx, rbx
        call    sm_require_place
        jmp     .argc_next
.argc_scalar:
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
        mov     rdx, [r12+NA_E]
        mov     ecx, [rdx+F_PTYPES+r13*4]
        mov     edx, [rbp-40]
        mov     r8d, E_TYPE
        call    sm_mismatch_code
        mov     edx, eax
        mov     rcx, rbx
        call    err_node
        mov     rdi, [rbp-40]
.argc_next:
        inc     r13d
        mov     rbx, [rbx+NA_NEXT]
        jmp     .argc
.argc_done:
        dec     qword [sm_calldepth]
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
        mov     rcx, r12
        call    sm_call_block
        mov     eax, [r12+NA_TTYPE]
        jmp     .fin
.call_undef:
        mov     rcx, [rbp-40]
        mov     rdx, [rbp-48]
        call    mod_bad_name              ; already reported
        test    eax, eax
        mov     eax, TY_ERROR
        jnz     .fin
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
        jne     .call_ns_bad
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
        mov     dword [rbp-64], 1         ; every one can be printed
        mov     rbx, [r12+NA_B]
.bi_arg:
        test    rbx, rbx
        jz      .bi_done
        mov     rcx, rbx
        call    check_expr
        mov     [rbp-40], eax
        mov     ecx, eax
        call    sm_has_text
        test    eax, eax
        jnz     .bi_printable
        mov     dword [rbp-64], 0
        mov     eax, [rbp-40]
        cmp     eax, TY_VOID
        je      .bi_unprintable
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        je      .bi_unprintable
        cmp     eax, TY_NULL
        je      .bi_unprintable
        mov     ecx, [rbp-40]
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
        jmp     .bi_arg
.bi_done:
        ; several are one text with spaces between them
        cmp     dword [rbp-64], 0
        je      .bi_void
        mov     rcx, [r12+NA_B]
        test    rcx, rcx
        jz      .bi_void
        mov     rbx, [rcx+NA_NEXT]
        test    rbx, rbx
        jnz     .bi_several
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_ENUM
        jne     .bi_void
        mov     rcx, [r12+NA_B]
        call    sm_as_text
        mov     [r12+NA_B], rax
        jmp     .bi_void
.bi_several:
        call    sm_as_text
        mov     [rbp-72], rax             ; the text so far
.bi_join:
        mov     rcx, rbx
        call    sm_node_at
        mov     [rbp-80], rax
        mov     rcx, rbx
        mov     rbx, [rbx+NA_NEXT]
        mov     qword [rcx+NA_NEXT], 0
        call    sm_as_text
        mov     r9, rax
        mov     r8, [rbp-72]
        mov     edx, TF_SPACED
        mov     rcx, [rbp-80]
        call    sm_text_call
        mov     [rbp-72], rax
        test    rbx, rbx
        jnz     .bi_join
        mov     [r12+NA_B], rax
.bi_void:
        mov     dword [r12+NA_TTYPE], TY_VOID
        mov     eax, TY_VOID
        jmp     .fin
.call_ns_bad:
        mov     rcx, r12
        call    sm_method
        test    eax, eax
        jnz     .call                     ; it calls a function now
        mov     eax, TY_ERROR
        jmp     .fin

.fin:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_method_fn(ecx = struct, rdx = name of a method, r8 = length) -> rax = its entry in
; the function table or 0; sm_mtok = a token with the name of that function
; ---------------------------------------------------------------------------
sm_method_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rdx
        mov     [rbp-32], r8
        call    sm_struct_at
        mov     r12, rax
        mov     ecx, [r12+8]
        add     ecx, [rbp-32]
        add     ecx, TK_SIZE + 8
        call    arena_alloc
        mov     rbx, rax
        mov     [sm_mtok], rax
        mov     dword [rbx+TK_TYPE], TT_IDENT
        lea     rax, [rbx+TK_SIZE]
        mov     [rbx+TK_PTR], rax
        mov     rcx, [r12]                ; `Point` of `Point@2`
        mov     edx, [r12+8]
        call    mod_plain
        mov     [rbp-40], rdx
        mov     r8, [rbx+TK_PTR]
        mov     r9, rdx
        call    .copy
        mov     byte [r8], '.'
        inc     r8
        mov     rcx, [rbp-24]
        mov     r9, [rbp-32]
        call    .copy
        mov     rcx, [r12]                ; and `@2`
        add     rcx, [rbp-40]
        mov     r9d, [r12+8]
        sub     r9, [rbp-40]
        call    .copy
        mov     rcx, [rbx+TK_PTR]
        mov     rdx, r8
        sub     rdx, rcx
        mov     [rbx+TK_LEN], edx
        call    sm_lookup_fn
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret
; (rcx = from, r8 = to, r9 = length) -> r8 behind it
.copy:
        test    r9, r9
        jz      .copied
        mov     al, [rcx]
        mov     [r8], al
        inc     rcx
        inc     r8
        dec     r9
        jmp     .copy
.copied:
        ret

; ---------------------------------------------------------------------------
; sm_struct_behind(ecx = type) -> eax = the struct it is or points to, -1: none,
;   -2: an undeclared one; edx = the type of that struct
; ---------------------------------------------------------------------------
sm_struct_behind:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-4], ecx
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .value
        mov     ecx, [rbp-4]
        call    ty_elem
        mov     [rbp-4], eax
        mov     ecx, eax
        call    ty_kind
.value:
        mov     ecx, -2
        cmp     eax, TY_NAMED
        je      .none
        mov     ecx, -1
        cmp     eax, TY_STRUCT
        jne     .none
        mov     ecx, [rbp-4]
        call    ty_sid
        mov     edx, [rbp-4]
        leave
        ret
.none:
        mov     eax, ecx
        leave
        ret

; ---------------------------------------------------------------------------
; sm_has_method(rcx = N_MEMBER `a.f`) -> eax = 1 when a is a variable whose struct has a
; method f; a module may be called a as well
; ---------------------------------------------------------------------------
sm_has_method:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .no
        call    node_name
        mov     [rbp-16], rax
        mov     [rbp-24], rdx
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jz      .global
        mov     ecx, [rax+L_TYPE]
        jmp     .type
.global:
        mov     rcx, [rbp-16]
        mov     rdx, [rbp-24]
        call    mod_own_name
        mov     rcx, rax
        call    sm_lookup_global
        test    rax, rax
        jz      .no
        mov     ecx, [rax+G_TYPE]
.type:
        call    sm_struct_behind
        test    eax, eax
        js      .no
        mov     ecx, eax
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
        mov     rdx, [rax+TK_PTR]
        mov     r8d, [rax+TK_LEN]
        call    sm_method_fn
        test    rax, rax
        jz      .no
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sm_self(rcx = checked value, edx = its type, r8 = node of the name of the method)
;   -> rax = its address, for `self`; 0: reported
; ---------------------------------------------------------------------------
sm_self:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     [rbp-24], r8
        mov     ecx, edx
        call    ty_kind
        mov     ecx, eax
        mov     rax, [rbp-8]
        cmp     ecx, TY_PTR
        je      .out
        cmp     dword [rax+NA_KIND], N_DEREF
        jne     .variable
        mov     rax, [rax+NA_A]
        jmp     .out
.variable:
        mov     rcx, rax
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .no_variable
        test    dword [rax+NA_FLAGS], FL_CONST
        jnz     .const
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jnz     .place
        mov     rcx, rax
        call    node_name
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jz      .place
        mov     dword [rax+L_ADDR], 1
        jmp     .place
.no_variable:
        mov     rcx, [rbp-8]
        call    sm_require_place
.place:
        mov     ecx, N_ADDR
        mov     rdx, [rbp-8]
        call    each_node
        mov     [rbp-32], rax
        mov     rcx, [rbp-8]
        mov     [rax+NA_A], rcx
        mov     ecx, [rbp-16]
        call    ty_ptr
        mov     ecx, eax
        mov     rax, [rbp-32]
        mov     [rax+NA_TTYPE], ecx
.out:
        leave
        ret
.const:
        lea     rcx, [rel t_self_const]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_CONST
        call    err_node
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; `at(self, Int) -> Ptr[T]` gives a struct `x[i]`, with `len(self) -> Int` also `for each`.
; sm_at_method(ecx = type, rdx = name, r8d = length, r9d = parameters) -> rax = its entry or
;   0, sm_mtok = a token with its name; a private one of another module is none
; ---------------------------------------------------------------------------
sm_at_method:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rdx
        mov     [rbp-16], r8d
        mov     [rbp-20], r9d
        call    sm_struct_behind
        test    eax, eax
        js      .none
        mov     ecx, eax
        mov     rdx, [rbp-8]
        mov     r8d, [rbp-16]
        call    sm_method_fn
        test    rax, rax
        jz      .none
        mov     [rbp-32], rax
        mov     rcx, [rax+F_NODE]
        mov     edx, [rcx+NA_FLAGS]
        test    edx, FL_SELF
        jz      .none
        mov     r8d, [rcx+NA_LINE]
        shr     r8d, MOD_SHIFT
        cmp     r8d, [mod_cur]
        je      .visible
        test    edx, FL_PUB
        jnz     .visible
        cmp     dword [dg_inst], 0        ; as in sm_method
        je      .none
        test    edx, FL_INST
        jnz     .none
.visible:
        mov     ecx, [rbp-20]
        cmp     [rax+F_NPARAM], ecx
        jne     .none
        cmp     ecx, 1
        jne     .element
        cmp     dword [rax+F_RET], TY_INT
        jne     .none
        jmp     .out
.element:
        cmp     dword [rax+F_PTYPES+4], TY_INT
        jne     .none
        mov     ecx, [rax+F_RET]
        cmp     ecx, TY_ERROR             ; of a generic itself
        je      .out
        call    ty_kind
        cmp     eax, TY_PTR
        mov     rax, [rbp-32]
        je      .out
.none:
        xor     eax, eax
.out:
        leave
        ret

; sm_at_call(rcx = node for the position, rdx = token with the name, r8 = arguments, the
; first has been checked) -> rax = a call
sm_at_call:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        mov     rdx, rcx
        mov     ecx, N_IDENT
        call    each_node
        mov     [rbp-32], rax
        mov     dword [rax+NA_FLAGS], FL_BOUND
        mov     rdx, [rbp-16]
        mov     [rax+NA_A], rdx
        mov     rcx, [rdx+TK_PTR]
        mov     [rax+NA_B], rcx
        mov     ecx, [rdx+TK_LEN]
        mov     [rax+NA_LEN], ecx
        mov     ecx, N_CALL
        mov     rdx, [rbp-8]
        call    each_node
        mov     rcx, [rbp-32]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-24]
        mov     [rax+NA_B], rcx
        leave
        ret

; ---------------------------------------------------------------------------
; sm_method(rcx = N_CALL of an N_MEMBER) -> eax = 1 when it is a call of a function now,
;   with the address of what is in front of the dot as its first argument; 0: reported
; ---------------------------------------------------------------------------
sm_method:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     rbx, rcx
        mov     r12, [rbx+NA_A]
        mov     r13, [r12+NA_A]           ; in front of the dot
        ; from here on the call covers that and the name
        mov     eax, [r12+NA_LINE]
        cmp     eax, [rbx+NA_LINE]
        jne     .placed
        mov     eax, [r12+NA_COL]
        add     eax, [r12+NA_SPAN]
        sub     eax, [rbx+NA_COL]
        jle     .placed
        mov     [rbx+NA_SPAN], eax
.placed:
        mov     dword [rbp-28], 1         ; the name of a struct?
        cmp     dword [r13+NA_KIND], N_TYPE
        je      .type
        cmp     dword [mod_n], 1
        ja      .value                    ; mod_bind did it
        mov     rcx, r12
        call    mod_type
        test    eax, eax
        jz      .value
.type:
        mov     rcx, r13
        call    mod_typed
        mov     ecx, [r13+NA_D]
        cmp     ecx, -1
        je      .no                       ; reported
        cmp     ecx, -3
        je      .not_struct
        mov     [rbp-32], ecx
        call    sm_struct_at
        cmp     dword [rax+ST_ENUM], 0
        jne     .not_struct
        jmp     .function
.value:
        mov     dword [rbp-28], 0
        cmp     dword [r13+NA_KIND], N_IDENT
        jne     .check
        mov     rcx, r13
        call    node_name
        mov     [rbp-48], rax
        mov     [rbp-56], rdx
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jnz     .check
        mov     rcx, [rbp-48]
        mov     rdx, [rbp-56]
        call    sm_lookup_global
        test    rax, rax
        jnz     .check
        mov     rcx, [rbp-48]
        mov     rdx, [rbp-56]
        call    mod_bad_name              ; already reported
        test    eax, eax
        jnz     .no
        lea     rcx, [rel t_undef]
        mov     rdx, r13
        jmp     .report
.check:
        inc     qword [sm_calldepth]
        cmp     qword [sm_calldepth], MAX_CALL_NEST + 1
        jne     .depth_ok
        lea     rcx, [rel t_call_deep]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_LIMIT
        call    err_node
.depth_ok:
        mov     rcx, r13
        call    check_expr
        dec     qword [sm_calldepth]
        mov     [rbp-36], eax
        cmp     eax, TY_ERROR
        je      .no
        mov     ecx, eax
        call    sm_struct_behind
        cmp     eax, -2
        je      .no
        cmp     eax, -1
        je      .not_struct
        mov     [rbp-32], eax
.function:
        mov     ecx, [rbp-32]
        mov     rax, [r12+NA_B]
        mov     rdx, [rax+TK_PTR]
        mov     r8d, [rax+TK_LEN]
        call    sm_method_fn
        test    rax, rax
        jz      .unknown
        mov     r8, [rax+F_NODE]
        mov     [rbp-64], r8
        mov     ecx, [r8+NA_LINE]
        shr     ecx, MOD_SHIFT
        cmp     ecx, [mod_cur]
        je      .visible
        test    dword [r8+NA_FLAGS], FL_PUB
        jnz     .visible
        ; what a generic was given is open to it: the module that declares the generic has to
        ; call the methods of the types it is used with
        cmp     dword [dg_inst], 0
        je      .closed
        test    dword [r8+NA_FLAGS], FL_INST
        jz      .visible
.closed:
        mov     rcx, [r8+NA_A]
        mov     edx, [r8+NA_LEN]
        mov     r9, r12
        call    mod_private
        jmp     .no
.visible:
        mov     eax, [r8+NA_FLAGS]
        and     eax, FL_SELF
        cmp     dword [rbp-28], 0
        je      .on_value
        lea     rcx, [rel t_with_self]
        test    eax, eax
        jnz     .report_name
        jmp     .convert
.on_value:
        lea     rcx, [rel t_no_self]
        test    eax, eax
        jz      .report_name
        mov     rcx, r13
        mov     edx, [rbp-36]
        mov     r8, r12
        call    sm_self
        test    rax, rax
        jz      .no
        mov     rcx, [rbx+NA_B]
        mov     [rax+NA_NEXT], rcx
        mov     [rbx+NA_B], rax
        or      dword [rbx+NA_FLAGS], FL_METHOD
.convert:
        mov     dword [r12+NA_KIND], N_IDENT
        or      dword [r12+NA_FLAGS], FL_BOUND
        mov     rax, [sm_mtok]
        mov     [r12+NA_A], rax
        mov     rcx, [rax+TK_PTR]
        mov     [r12+NA_B], rcx
        mov     ecx, [rax+TK_LEN]
        mov     [r12+NA_LEN], ecx
        mov     eax, 1
        jmp     .out
.not_struct:
        lea     rcx, [rel t_no_methods]
        jmp     .report_name
.unknown:
        lea     rcx, [rel t_no_method]
.report_name:
        mov     rdx, r12
.report:
        mov     r12, rdx
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNDEF_FN
        call    err_node
.no:
        xor     eax, eax
.out:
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
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_KIND], N_TYPE
        je      .enum
        cmp     dword [mod_n], 1
        ja      .value                    ; mod_bind did it
        call    mod_enum
        test    eax, eax
        jz      .value
.enum:
        mov     rcx, [rbp-24]
        call    sm_enum_value
        jmp     .out
.value:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    check_expr
        mov     [rbp-32], eax
        cmp     eax, TY_ERROR
        je      .err
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        je      .pointer
        cmp     eax, TY_STRUCT
        jne     .not_struct
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    sm_require_place
.struct:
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
        mov     edx, [r12+24]
        mov     [rcx+NA_SLOT], edx
        ; a field of an unknown type (reported at the struct) is an error
        mov     ecx, [r12+16]
        xor     r8d, r8d
        call    ty_has_unknown
        mov     edx, [r12+16]
        test    eax, eax
        jz      .field_type
        mov     edx, TY_ERROR
.field_type:
        mov     rcx, [rbp-24]
        mov     [rcx+NA_TTYPE], edx
        mov     eax, edx
        jmp     .out
; p.x is (*p).x
.pointer:
        mov     ecx, [rbp-32]
        call    ty_elem
        mov     [rbp-40], eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .not_struct
        mov     ecx, N_DEREF
        mov     rdx, [rbp-24]
        mov     rdx, [rdx+NA_A]
        call    each_node
        mov     rcx, [rbp-24]
        mov     rdx, [rcx+NA_A]
        mov     [rax+NA_A], rdx
        mov     [rcx+NA_A], rax
        mov     ecx, [rbp-40]
        mov     [rax+NA_TTYPE], ecx
        mov     [rbp-32], ecx
        jmp     .struct
.not_struct:
        ; a value of an undeclared type was already reported (E0111)
        mov     ecx, [rbp-32]
        call    ty_kind
        cmp     eax, TY_NAMED
        je      .err
        mov     ecx, [rbp-32]
        call    ty_kind
        lea     rcx, [rel t_not_struct]
        mov     r12d, E_NOTAGG
        cmp     eax, TY_NULL
        jne     .ns_report
        lea     rcx, [rel t_null_use]
        mov     r12d, E_NULL
.ns_report:
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, r12d
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .out
.no_field:
        mov     ecx, [rbp-36]
        mov     rax, [rbp-24]
        mov     rax, [rax+NA_B]
        mov     rdx, [rax+TK_PTR]
        mov     r8d, [rax+TK_LEN]
        call    sm_method_fn
        lea     rcx, [rel t_no_field]
        lea     rdx, [rel t_is_method]
        test    rax, rax
        cmovnz  rcx, rdx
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
; ---------------------------------------------------------------------------
; sm_shift_check(rcx = shift count node)
;   A literal count (an Int literal, or a negated one) outside 0..63 is E0125.
;   Any other count is checked at run time by the generated code.
; ---------------------------------------------------------------------------
sm_shift_check:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rax, rcx
        cmp     dword [rax+NA_KIND], N_INTLIT
        jne     .try_neg
        cmp     qword [rax+NA_A], 63          ; unsigned: 2^63 is out of range too
        ja      .bad
        jmp     .ok
.try_neg:
        cmp     dword [rax+NA_KIND], N_UNOP
        jne     .ok
        cmp     dword [rax+NA_OP], TT_MINUS
        jne     .ok
        mov     rax, [rax+NA_A]
        cmp     dword [rax+NA_KIND], N_INTLIT
        jne     .ok
        mov     [rbp-8], rax                  ; report on the literal itself: the
                                              ; unary node carries a later position
        cmp     qword [rax+NA_A], 0           ; -0 is 0
        jne     .bad
.ok:
        leave
        ret
.bad:
        lea     rcx, [rel t_shift_range]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_SHIFT
        call    err_node
        leave
        ret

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
        mov     ecx, eax
        lea     rdx, [t_at]
        mov     r8d, 2
        mov     r9d, 2
        call    sm_at_method
        test    rax, rax
        jnz     .method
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
        je      .index_ok
        mov     ecx, [rbp-28]
        call    ty_kind
        cmp     eax, TY_ENUM
        jne     .bad_index
.index_ok:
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
.method:                                  ; x[i] is *x.at(i)
        mov     rbx, [sm_mtok]
        mov     rcx, [r12+NA_A]
        mov     edx, [rbp-24]
        mov     r8, r12
        call    sm_self
        test    rax, rax
        jz      .err
        mov     rcx, [r12+NA_B]
        mov     [rax+NA_NEXT], rcx
        mov     rcx, r12
        mov     rdx, rbx
        mov     r8, rax
        call    sm_at_call
        or      dword [rax+NA_FLAGS], FL_METHOD
        mov     dword [r12+NA_KIND], N_DEREF
        mov     [r12+NA_A], rax
        mov     qword [r12+NA_B], 0
        mov     rcx, rax
        call    check_expr
        cmp     eax, TY_ERROR
        je      .err
        mov     ecx, eax
        call    ty_elem
        mov     [r12+NA_TTYPE], eax
        jmp     .out
.not_array:
        mov     ecx, [rbp-24]
        call    ty_kind
        lea     rcx, [rel t_not_array]
        mov     ebx, E_NOTAGG
        cmp     eax, TY_PTR
        jne     .na_null
        lea     rcx, [rel t_ptr_index]
        mov     ebx, E_PTROP
.na_null:
        cmp     eax, TY_NULL
        jne     .na_report
        lea     rcx, [rel t_null_use]
        mov     ebx, E_NULL
.na_report:
        call    tail_str
        mov     rcx, r12
        mov     edx, ebx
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

; ---------------------------------------------------------------------------
; sm_addr(rcx = N_ADDR node) -> eax = Ptr[operand type]
; ---------------------------------------------------------------------------
sm_addr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    check_expr
        mov     [rbp-12], eax
        cmp     eax, TY_ERROR
        je      .err
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_DEREF
        je      .ok
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .not_place
        test    dword [rax+NA_FLAGS], FL_CONST
        jnz     .const
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jnz     .ok
        ; the root is a local: its scope may not give the slot back, or a
        ; stored pointer would alias whatever reuses it
        mov     rcx, rax
        call    node_name
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jz      .ok
        mov     dword [rax+L_ADDR], 1
.ok:
        mov     ecx, [rbp-12]
        call    ty_ptr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_TTYPE], eax
        leave
        ret
.not_place:
        lea     rcx, [rel t_addr_place]
        jmp     .report
.const:
        lea     rcx, [rel t_addr_const]
.report:
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_ADDR
        call    err_node
.err:
        mov     eax, TY_ERROR
        leave
        ret

; ---------------------------------------------------------------------------
; sm_deref(rcx = N_DEREF node) -> eax = pointee type
; ---------------------------------------------------------------------------
sm_deref:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    check_expr
        mov     [rbp-12], eax
        cmp     eax, TY_ERROR
        je      .err
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .not_ptr
        mov     ecx, [rbp-12]
        call    ty_elem
        cmp     eax, TY_VOID              ; the declaration was reported
        je      .err
        mov     rcx, [rbp-8]
        mov     [rcx+NA_TTYPE], eax
        leave
        ret
.not_ptr:
        cmp     eax, TY_NULL
        je      .null
        lea     rcx, [rel t_deref]
        call    tail_str
        mov     edx, E_NODEREF
        jmp     .report
.null:
        lea     rcx, [rel t_null_use]
        call    tail_str
        mov     edx, E_NULL
.report:
        mov     rcx, [rbp-8]
        call    err_node
.err:
        mov     eax, TY_ERROR
        leave
        ret

; sm_new(rcx = N_NEW node) -> eax = Ptr[T]
;   The parser set NA_C = T and NA_TTYPE = Ptr[T]; only T is validated here.
; ---------------------------------------------------------------------------
sm_new:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        cmp     dword [rcx+NA_TTYPE], TY_ERROR
        je      .err
        mov     ecx, [rcx+NA_C]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .known
        mov     rcx, [rbp-8]
        mov     ecx, [rcx+NA_C]
        call    tail_unknown_type
        mov     rcx, [rbp-8]
        mov     edx, E_TYPE_NAME
        call    err_node
        jmp     .err
.known:
        ; rejects Void and AnyType, directly or behind further pointers
        mov     rax, [sm_errs]
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     edx, [rcx+NA_TTYPE]
        call    sm_check_pointee
        mov     rax, [sm_errs]
        cmp     rax, [rbp-16]
        jne     .err
        mov     rcx, [rbp-8]
        mov     eax, [rcx+NA_TTYPE]
        leave
        ret
.err:
        mov     eax, TY_ERROR
        leave
        ret

; ---------------------------------------------------------------------------
; sm_delete(rcx = N_DELETE node) -- the operand must be a pointer or null
; ---------------------------------------------------------------------------
sm_delete:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    mod_bind
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    check_expr
        cmp     eax, TY_ERROR
        je      .done
        cmp     eax, TY_NULL
        je      .done
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_PTR
        je      .done
        lea     rcx, [rel t_delete]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        mov     edx, E_DELETE
        call    err_node
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_place_root(rcx = expression) -> rax = what its field/index chain starts at
sm_place_root:
        mov     rax, rcx
.walk:
        cmp     dword [rax+NA_KIND], N_INDEX
        je      .up
        cmp     dword [rax+NA_KIND], N_MEMBER
        jne     .done
.up:
        mov     rax, [rax+NA_A]
        jmp     .walk
.done:
        ret

; ===========================================================================
; escape check (E0120): a value that may hold a local's address must not be
; returned or stored directly in a global. Flow-insensitive: one mark per
; local, keyed by its frame offset (unique per variable), propagated to a fixed
; point before the sinks are reported. Stores through pointers are not
; tracked, so this is not memory safety.
; ===========================================================================
%define TAINT_SLOTS MAX_VARS            ; indexed by NA_VID
%define TM_LOCAL 1                      ; may hold, or lead to, a local's address
%define TM_OUT   2                      ; may point into memory that outlives the frame
%define TM_ADDR  4                      ; a pointer-bearing local whose address is taken
%define TM_GLB   8                      ; OUT because it came from a global
%define TM_P0    16                     ; PARAM0..3 = 16,32,64,128: may hold the value of a parameter of that group
%define TM_PARAMS 0F0h
%define TM_HELD  100h                   ; something of this class was put in global memory
%define TM_READ  1E00h                  ; bits 9-12: holds something read through a parameter of that group
%define TM_LEADS 1E000h                 ; bits 13-16: leads to memory that holds the value of one
%define TM_VALUE 1FEFBh                 ; every bit but ADDRTAKEN and HELD

; ---------------------------------------------------------------------------
; sm_fn_record(rcx = fn node) -> rax = its record in the function table, or 0
;   (a duplicate declaration has none)
; ---------------------------------------------------------------------------
sm_fn_record:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    node_name
        mov     rcx, rax
        call    sm_lookup_fn
        test    rax, rax
        jz      .done
        mov     rcx, [rbp-8]
        cmp     [rax+F_NODE], rcx
        je      .done
        xor     eax, eax
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_sum_or(ecx = summary bits) -- grow the summary of the function being walked
; ---------------------------------------------------------------------------
sm_sum_or:
        mov     rax, [sm_curF]
        test    rax, rax
        jz      .done
        mov     edx, [rax+F_SUM]
        mov     r8d, edx
        or      edx, ecx
        cmp     edx, r8d
        je      .done
        mov     [rax+F_SUM], edx
        mov     dword [sm_sum_changed], 1
.done:
        ret

; -------------------------------------------------------------------------
; sm_sum2_or(ecx = result/store bits) -- like sm_sum_or, for F_SUM2
; -------------------------------------------------------------------------
sm_sum2_or:
        mov     rax, [sm_curF]
        test    rax, rax
        jz      .done
        mov     edx, [rax+F_SUM2]
        mov     r8d, edx
        or      edx, ecx
        cmp     edx, r8d
        je      .done
        mov     [rax+F_SUM2], edx
        mov     dword [sm_sum_changed], 1
.done:
        ret

; sm_sum3_or(ecx = bits) -- the same for F_SUM3
sm_sum3_or:
        mov     rax, [sm_curF]
        test    rax, rax
        jz      .done
        mov     edx, [rax+F_SUM3]
        mov     r8d, edx
        or      edx, ecx
        cmp     edx, r8d
        je      .done
        mov     [rax+F_SUM3], edx
        mov     dword [sm_sum_changed], 1
.done:
        ret

; sm_params_in(ecx = marks) -> eax = the groups of parameters in them, in whatever way
; (keeps ecx)
sm_params_in:
        mov     eax, ecx
        shr     eax, 4
        mov     edx, ecx
        shr     edx, 9
        or      eax, edx
        shr     edx, 4
        or      eax, edx
        and     eax, 15
        ret

; sm_led(edx = marks) -> edx = the marks of something that leads to such a value (keeps the
; others but r8)
sm_led:
        mov     r8d, edx
        and     r8d, TM_PARAMS
        shl     r8d, 9
        or      edx, r8d
        ret

; sm_loaded(eax = marks) -> eax = the marks of what is read through such a pointer
sm_loaded:
        mov     ecx, eax
        and     ecx, TM_LOCAL | TM_OUT | TM_GLB | TM_READ
        mov     edx, eax
        and     edx, TM_PARAMS
        shl     edx, 5
        or      ecx, edx
        and     eax, TM_LEADS
        or      ecx, eax
        shr     eax, 9
        or      ecx, eax
        mov     eax, ecx
        ret

; sm_taint_leak(ecx = marks) -- a value with them is put in a global
sm_taint_leak:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     eax, ecx
        shr     ecx, 9
        or      ecx, eax
        shr     ecx, 4
        and     ecx, 15
        call    sm_sum_or
        mov     ecx, [rbp-8]
        and     ecx, TM_READ
        shl     ecx, 7
        call    sm_sum3_or
        leave
        ret

; ---------------------------------------------------------------------------
; sm_escape_all -- summaries to a fixed point over every function (recursion
;   included), then one reporting pass per function
; ---------------------------------------------------------------------------
sm_escape_all:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        xor     ebx, ebx
.zero:
        cmp     rbx, [sm_nfunc]
        jae     .rounds
        imul    rax, rbx, FN_SIZE
        add     rax, [sm_fns]
        mov     dword [rax+F_SUM], 0
        mov     dword [rax+F_SUM2], 0
        mov     dword [rax+F_SUM3], 0
        mov     rcx, rax
        call    sm_escape_runtime
        inc     rbx
        jmp     .zero
.rounds:
        mov     dword [sm_sum_changed], 0
        mov     r12d, 0                   ; 0 = summary pass, 1 = report pass
.each_pass:
        mov     rbx, [sm_nfunc]
        test    rbx, rbx
        jz      .out
        xor     ebx, ebx
.fn:
        cmp     rbx, [sm_nfunc]
        jae     .pass_done
        imul    rax, rbx, FN_SIZE
        add     rax, [sm_fns]
        mov     rcx, [rax+F_NODE]
        mov     edx, r12d
        call    sm_escape_fn
        inc     rbx
        jmp     .fn
.pass_done:
        test    r12d, r12d
        jnz     .out
        cmp     dword [sm_sum_changed], 0
        jne     .rounds                   ; summaries only grow: this ends
        mov     r12d, 1
        jmp     .each_pass
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; sm_escape_runtime(rcx = function entry) -- what a function of the runtime gives back may
; be, or lie in, what it was given
sm_escape_runtime:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     rax, [rcx+F_NODE]
        test    dword [rax+NA_FLAGS], FL_EXTERN
        jz      .done
        mov     rcx, [rax+NA_B]
        mov     [rbp-16], rcx
        mov     ecx, [rax+NA_D]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .done
        mov     dword [rbp-20], 0
.param:
        mov     rax, [rbp-16]
        test    rax, rax
        jz      .done
        mov     ecx, [rax+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .next
        mov     ecx, [rbp-20]
        and     ecx, 3
        mov     rax, [rbp-8]
        bts     dword [rax+F_SUM2], ecx
.next:
        inc     dword [rbp-20]
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .param
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_escape_fn(rcx = fn node, edx = 1 to report)
; ---------------------------------------------------------------------------
sm_escape_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-28], edx
        test    dword [rcx+NA_FLAGS], FL_GENERIC
        jnz     .done
        test    dword [rcx+NA_FLAGS], FL_CHECKED
        jz      .done
        call    sm_ctx
        mov     rcx, [rbp-8]
        call    sm_fn_record
        mov     [sm_curF], rax
        test    rax, rax
        jz      .done
        mov     eax, [rax+F_NVAR]
        mov     [sm_cur_nvar], eax
        xor     eax, eax
        lea     rdx, [rel sm_taint]
.clear:
        mov     dword [rdx+rax*4], 0
        lea     rcx, [rel sm_alias]
        mov     [rcx+rax*2], ax
        lea     rcx, [rel sm_alias_cls]
        mov     dword [rcx+rax*4], 0
        lea     rcx, [rel sm_each_of]
        mov     qword [rcx+rax*8], 0
        inc     eax
        cmp     eax, TAINT_SLOTS
        jb      .clear
        ; a pointer parameter leads into the caller's memory: OUT, and it
        ; carries its own PARAM bit so summaries can follow it
        mov     rcx, [rbp-8]
        mov     rax, [rcx+NA_B]
        mov     [rbp-16], rax
        mov     dword [rbp-24], TM_P0
.seed:
        mov     rax, [rbp-16]
        test    rax, rax
        jz      .seeded
        mov     ecx, [rax+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .seed_next
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_VID]
        mov     edx, TM_OUT
        or      edx, [rbp-24]
        call    sm_taint_or
.seed_next:
        mov     eax, [rbp-24]
        add     eax, eax
        cmp     eax, TM_P0 << 4
        jb      .seed_group
        mov     eax, TM_P0                ; the fifth shares the bit of the first
.seed_group:
        mov     [rbp-24], eax
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .seed
.seeded:
        mov     rcx, [rbp-8]
        mov     ecx, [rcx+NA_D]
        xor     edx, edx
        call    sm_has_ptr
        mov     [sm_ret_has_ptr], eax
        mov     dword [sm_taint_report], 0
.again:
        mov     dword [sm_taint_changed], 0
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_C]
        call    sm_taint_walk
        call    sm_alias_spread
        cmp     dword [sm_taint_changed], 0
        jne     .again                    ; marks only get added: this ends
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    sm_alias_held
        cmp     dword [rbp-28], 0
        je      .done
        mov     dword [sm_taint_report], 1
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_C]
        call    sm_taint_walk
        mov     dword [sm_taint_report], 0
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_has_ptr(ecx = type, edx = depth) -> eax = 1 if a value of it holds a
;   pointer anywhere inside
; ---------------------------------------------------------------------------
sm_has_ptr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-12], edx
        cmp     edx, 64                   ; recursive structs are already errors
        ja      .no
        call    ty_kind
        cmp     eax, TY_PTR
        je      .yes
        cmp     eax, TY_ARRAY
        je      .array
        cmp     eax, TY_STRUCT
        jne     .no
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     ecx, [rax+24]
        mov     [rbp-16], ecx             ; field cursor
        mov     ecx, [rax+28]
        mov     [rbp-20], ecx             ; fields left
.field:
        cmp     dword [rbp-20], 0
        jle     .no
        mov     ecx, [rbp-16]
        call    sm_field_at
        mov     ecx, [rax+16]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_has_ptr
        test    eax, eax
        jnz     .yes
        inc     dword [rbp-16]
        dec     dword [rbp-20]
        jmp     .field
.array:
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        mov     edx, [rbp-12]
        inc     edx
        call    sm_has_ptr
        leave
        ret
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_root(rcx = place) -> rax = the variable or `*p` it lives in,
;   seeing through `*&x`
; ---------------------------------------------------------------------------
sm_taint_root:
        sub     rsp, 40
.again:
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_DEREF
        jne     .done
        mov     rcx, [rax+NA_A]
        cmp     dword [rcx+NA_KIND], N_ADDR
        jne     .done
        mov     rcx, [rcx+NA_A]
        jmp     .again
.done:
        add     rsp, 40
        ret

; sm_each_place(rcx = expression) -> rax = the `&place` a variable of a `for each` was made
; of, or the expression itself
sm_each_place:
        mov     rax, rcx
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .done
        test    dword [rcx+NA_FLAGS], FL_GLOBAL
        jnz     .done
        mov     edx, [rcx+NA_VID]
        cmp     edx, TAINT_SLOTS
        jae     .done
        lea     r8, [rel sm_each_of]
        mov     rdx, [r8+rdx*8]
        test    rdx, rdx
        cmovnz  rax, rdx
.done:
        ret

; ---------------------------------------------------------------------------
; sm_marks_of(rcx = expression) -> eax = the marks of its value, edx = those of what is read
;   through the pointer it gives, or through one in its value. Both at once, because either
;   may need the other for every argument of a call, and calls can be nested deeply.
; ---------------------------------------------------------------------------
sm_marks_of:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        test    rcx, rcx
        jz      .no
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_ADDR
        je      .addr
        cmp     eax, N_ASSIGN
        je      .assign
        ; anything else can only carry an address inside a pointer
        mov     ecx, [rcx+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .no
        mov     rcx, [rbp-8]
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_MEMBER
        je      .base
        cmp     eax, N_INDEX
        je      .base
        cmp     eax, N_DEREF
        je      .deref
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .call_all
        jmp     .no                       ; new, null
.addr:
        cmp     dword [rcx+NA_TTYPE], TY_UNKNOWN
        je      .no                       ; rejected `&`
        mov     rcx, [rcx+NA_A]
        call    sm_taint_root
        mov     rcx, rax
        cmp     dword [rax+NA_KIND], N_DEREF
        je      .through                  ; &(*p).f points where p does
        mov     dword [rbp-20], TM_LOCAL  ; also of a value a call gave back
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .place
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jz      .place
        mov     dword [rbp-20], TM_OUT | TM_GLB ; &global outlives every frame
.place:
        call    sm_marks_of
        mov     edx, eax
        mov     eax, [rbp-20]
        leave
        ret
.through:
        mov     rcx, [rax+NA_A]
        call    sm_marks_of
        leave
        ret
.assign:
        mov     rcx, [rcx+NA_B]
        call    sm_marks_of
        leave
        ret
.ident:
        mov     eax, TM_OUT | TM_GLB      ; a global pointer leads outside the frame
        test    dword [rcx+NA_FLAGS], FL_GLOBAL
        jnz     .value
        mov     eax, [rcx+NA_VID]
        cmp     eax, TAINT_SLOTS
        jae     .no
        lea     rdx, [rel sm_taint]
        mov     eax, [rdx+rax*4]
        and     eax, TM_VALUE
        mov     [rbp-20], eax
        call    sm_each_place
        cmp     rax, [rbp-8]
        mov     rcx, rax
        mov     eax, [rbp-20]
        je      .value
        call    sm_marks_of
        mov     eax, [rbp-20]
        leave
        ret
.base:
        mov     rcx, [rcx+NA_A]
        call    sm_marks_of
        jmp     .value
.deref:
        mov     rcx, [rcx+NA_A]
        call    sm_marks_of
        mov     eax, edx
; eax = the marks of the value; what it leads to follows from them
.value:
        mov     [rbp-20], eax
        call    sm_loaded
        mov     edx, eax
        mov     eax, [rbp-20]
        leave
        ret
.call:
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .call_all
        mov     rax, [rcx+NA_E]
        test    rax, rax
        jz      .call_all
        mov     eax, [rax+F_SUM2]         ; the result carries only what the callee returns
        mov     [rbp-36], eax
        xor     edx, edx
        test    eax, 16
        jz      .c_args
        mov     edx, TM_OUT | TM_GLB
.c_args:
        mov     [rbp-20], edx             ; of the value
        mov     [rbp-28], edx             ; and of what is read through it
        mov     rax, [rcx+NA_B]
        mov     [rbp-16], rax
        mov     dword [rbp-24], 0
.c_arg:
        mov     rcx, [rbp-16]
        test    rcx, rcx
        jz      .c_done
        mov     eax, [rbp-36]
        mov     ecx, [rbp-24]
        shr     eax, cl
        mov     [rbp-32], eax             ; bits 0, 12 and 16 are those of this argument
        test    eax, 1 | 1 << 12 | 1 << 16
        jz      .c_next
        mov     rcx, [rbp-16]
        call    sm_marks_of
        mov     [rbp-40], eax
        mov     [rbp-44], edx
        mov     eax, edx
        call    sm_reached
        mov     [rbp-48], eax
        test    dword [rbp-32], 1
        jz      .c_read
        mov     eax, [rbp-40]
        or      [rbp-20], eax
        mov     eax, [rbp-44]
        or      [rbp-28], eax
.c_read:
        test    dword [rbp-32], 1 << 12
        jz      .c_leads
        mov     eax, [rbp-48]
        or      [rbp-20], eax
        or      [rbp-28], eax
.c_leads:
        test    dword [rbp-32], 1 << 16
        jz      .c_next
        mov     edx, [rbp-40]
        mov     eax, edx
        or      eax, [rbp-48]
        or      [rbp-28], eax
        call    sm_led
        or      [rbp-20], edx
.c_next:
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        mov     eax, [rbp-24]
        inc     eax
        and     eax, 3
        mov     [rbp-24], eax
        jmp     .c_arg
.c_done:
        mov     eax, [rbp-20]
        mov     edx, [rbp-28]
        leave
        ret
; an array, or a call without a function record: whatever one of them does
.call_all:
        mov     rax, [rcx+NA_B]
        mov     [rbp-16], rax
        mov     dword [rbp-28], 0
.arg:
        mov     rcx, [rbp-16]
        test    rcx, rcx
        jz      .args_done
        call    sm_marks_of
        or      [rbp-28], eax
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .arg
.args_done:
        mov     eax, [rbp-28]
        jmp     .value
.no:
        xor     eax, eax
        xor     edx, edx
        leave
        ret

; sm_taint_of(rcx = expression) -> eax = the marks of its value
sm_taint_of equ sm_marks_of

; sm_reach_of(rcx = expression) -> eax = the marks of what is read through it, in one step or
;   any number of them; sm_reached(eax = those after one step) -> eax = the same
sm_reach_of:
        sub     rsp, 40
        call    sm_marks_of
        mov     eax, edx
        add     rsp, 40
sm_reached:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], eax
        call    sm_loaded
        or      eax, [rbp-8]
        mov     [rbp-8], eax
        call    sm_loaded
        or      eax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_or(ecx = variable id, edx = mark bits) -- add bits, note a change
; ---------------------------------------------------------------------------
sm_taint_or:
        mov     ecx, ecx
        cmp     ecx, TAINT_SLOTS
        jae     .done
        lea     rax, [rel sm_taint]
        mov     r8d, [rax+rcx*4]
        mov     r9d, r8d
        or      r9d, edx
        cmp     r9d, r8d
        je      .done
        mov     [rax+rcx*4], r9d
        mov     dword [sm_taint_changed], 1
.done:
        ret

; ---------------------------------------------------------------------------
; sm_taint_mark(rcx = variable node: N_VARDECL or local N_IDENT, edx = bits)
; ---------------------------------------------------------------------------
sm_taint_mark:
        mov     ecx, [rcx+NA_VID]
        jmp     sm_taint_or

; ---------------------------------------------------------------------------
; sm_escape_report(rcx = the offending value, rdx = message)
; ---------------------------------------------------------------------------
sm_escape_report:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rcx, rdx
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_ADDR
        call    err_node
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_walk(rcx = node) -- visit every statement and expression under it,
;   applying each store and, on the last pass, checking the two sinks
; ---------------------------------------------------------------------------
sm_taint_walk:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BLOCK
        je      .list_a
        cmp     eax, N_CALL
        je      .callnode
        cmp     eax, N_ARRAY
        je      .list_b
        cmp     eax, N_VARDECL
        je      .vardecl
        cmp     eax, N_RETURN
        je      .ret
        cmp     eax, N_ASSIGN
        je      .assign
        cmp     eax, N_EXPRSTMT
        je      .one
        cmp     eax, N_DELETE
        je      .one
        cmp     eax, N_UNOP
        je      .one
        cmp     eax, N_INCDEC
        je      .one
        cmp     eax, N_MEMBER
        je      .one
        cmp     eax, N_ADDR
        je      .addrn
        cmp     eax, N_DEREF
        je      .one
        cmp     eax, N_BINOP
        je      .two
        cmp     eax, N_INDEX
        je      .two
        cmp     eax, N_WHILE
        je      .two
        cmp     eax, N_IF
        je      .three
        cmp     eax, N_FOR
        je      .four
        jmp     .done                     ; leaves
.four:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_D]
        call    sm_taint_walk
.three:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_C]
        call    sm_taint_walk
.two:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    sm_taint_walk
.one:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_taint_walk
        jmp     .done
.callnode:
        mov     rax, [rcx+NA_B]
        mov     [rbp-16], rax
.citem:
        mov     rcx, [rbp-16]
        test    rcx, rcx
        jz      .cdone
        call    sm_taint_walk
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .citem
.cdone:
        mov     rcx, [rbp-8]
        call    sm_taint_call
        jmp     .done
.list_a:
        mov     rax, [rcx+NA_A]
        jmp     .list
.list_b:
        mov     rax, [rcx+NA_B]
.list:
        mov     [rbp-16], rax
.item:
        mov     rcx, [rbp-16]
        test    rcx, rcx
        jz      .done
        call    sm_taint_walk
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .item
.vardecl:
        mov     rcx, [rcx+NA_C]
        call    sm_taint_walk
        mov     rcx, [rbp-8]
        mov     ecx, [rcx+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .var_marks
        mov     rax, [rbp-8]              ; the variable shares what it is made of
        mov     rcx, [rax+NA_C]
        mov     edx, [rax+NA_VID]
        call    sm_alias_roots
.var_marks:
        mov     rcx, [rbp-8]
        mov     rax, [rcx+NA_C]
        test    dword [rcx+NA_FLAGS], FL_EACH
        jz      .var_value
        test    rax, rax
        jz      .var_value
        cmp     dword [rax+NA_KIND], N_ADDR
        jne     .var_value
        mov     edx, [rcx+NA_VID]
        cmp     edx, TAINT_SLOTS
        jae     .var_value
        lea     r8, [rel sm_each_of]
        mov     [r8+rdx*8], rax
.var_value:
        mov     rcx, rax
        call    sm_taint_of
        test    eax, eax
        jz      .done
        mov     edx, eax
        mov     rcx, [rbp-8]
        call    sm_taint_mark
        jmp     .done
.ret:
        mov     rcx, [rcx+NA_A]
        call    sm_taint_walk
        cmp     dword [sm_ret_has_ptr], 0
        je      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_taint_of
        mov     [rbp-20], eax
        mov     ecx, eax
        shr     ecx, 4
        and     ecx, 15                   ; parameters that flow into the result
        mov     edx, eax
        and     edx, TM_READ | TM_LEADS
        shl     edx, 3
        or      ecx, edx                  ; are read for it, or are what it leads to
        test    dword [rbp-20], TM_GLB
        jz      .ret_sum
        or      ecx, 16                   ; the result may be global memory
.ret_sum:
        mov     [rbp-24], ecx
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        mov     edx, -1
        call    sm_alias_roots
        mov     ecx, eax
        call    sm_alias_marks            ; marks of everything it may share
        mov     [rbp-28], eax
        ; others of its class are not the value, but may reach it or be reached
        mov     ecx, eax
        call    sm_params_in
        mov     ecx, eax
        shl     ecx, 12
        test    dword [rbp-28], TM_GLB | TM_HELD
        jz      .ret_class
        or      ecx, 16
.ret_class:
        or      ecx, [rbp-24]
        call    sm_sum2_or
        cmp     dword [sm_taint_report], 0
        je      .done
        test    dword [rbp-20], TM_LOCAL
        jz      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        lea     rdx, [rel t_esc_ret]
        call    sm_escape_report
        jmp     .done
.addrn:
        ; `&v` of a pointer-bearing local: a store through a pointer may reach it
        mov     rcx, [rcx+NA_A]
        call    sm_taint_walk
        mov     rcx, [rbp-8]
        cmp     dword [rcx+NA_TTYPE], TY_UNKNOWN
        je      .done
        mov     rcx, [rcx+NA_A]
        call    sm_taint_root
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .done
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jnz     .done
        mov     [rbp-16], rax
        mov     ecx, [rax+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .done
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_VID]
        mov     edx, TM_ADDR
        call    sm_taint_or
        jmp     .done
.assign:
        mov     rcx, [rcx+NA_A]
        call    sm_taint_walk
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    sm_taint_walk
        mov     rcx, [rbp-8]
        cmp     dword [rcx+NA_OP], TT_ASSIGN
        jne     .done
        ; a target that is not a place (already reported) stores nowhere: the
        ; NA_A of such a node is no pointer expression, a call's is the callee's
        ; name, whose NA_VID of 0 would stand for the first variable
        mov     rcx, [rcx+NA_A]
        call    sm_taint_root
        cmp     dword [rax+NA_KIND], N_IDENT
        je      .place
        cmp     dword [rax+NA_KIND], N_DEREF
        jne     .done
.place:
        mov     rcx, [rbp-8]
        call    sm_alias_assign           ; rcx = the assignment
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    sm_taint_of
        test    eax, eax
        jz      .done
        mov     [rbp-20], eax             ; the value's marks
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_taint_root
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .through                  ; `*E = v`, `(*E).f = v`
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jnz     .global
        mov     rcx, rax
        mov     edx, [rbp-20]
        call    sm_taint_mark
        jmp     .done
.through:
        mov     rdx, [rax+NA_A]
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        mov     r8d, [rbp-20]
        lea     r9, [rel t_esc_thru]
        call    sm_taint_store
        jmp     .done
.global:
        mov     ecx, [rbp-20]
        call    sm_taint_leak
        cmp     dword [sm_taint_report], 0
        je      .done
        test    dword [rbp-20], TM_LOCAL
        jz      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        lea     rdx, [rel t_esc_glob]
        call    sm_escape_report
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_store(rcx = node the report points at, rdx = the pointer E stored
;   through, r8d = the stored value's marks, r9 = message if it is an error)
;   A store through the pointer E:
;   * parameters stored: through a global pointer they leak, through another
;     parameter's referent they are a summary edge
;   * E may point outside the frame and the value is a local's address: E0120
;   * E may point to a local: every ADDRTAKEN variable may have been written
;   * the variable E is read from (a heap handle too) now leads to the value
; ---------------------------------------------------------------------------
sm_taint_store:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-20], r8d
        mov     [rbp-48], r9
        mov     rcx, rdx
        call    sm_taint_of
        mov     [rbp-24], eax             ; marks of the pointer E
        ; summary edges: parameter m stored into global memory or into the
        ; referent of parameter k
        test    eax, TM_GLB
        jz      .edges
        mov     ecx, [rbp-20]
        call    sm_taint_leak
.edges:
        mov     ecx, [rbp-24]
        call    sm_params_in
        mov     [rbp-36], eax             ; k, one bit each
        test    eax, eax
        jz      .so_done
        mov     dword [rbp-32], 0         ; m
.sum_m:
        mov     ecx, [rbp-32]
        cmp     ecx, 4
        jae     .sum_done
        mov     eax, [rbp-20]
        mov     edx, eax
        shr     edx, 9
        or      edx, eax                  ; its value, or something that leads to it
        shr     edx, 4
        bt      edx, ecx
        jnc     .sum_read
        shl     ecx, 2
        add     ecx, 8
        mov     eax, [rbp-36]
        shl     eax, cl
        mov     ecx, eax
        call    sm_sum_or
.sum_read:
        mov     ecx, [rbp-32]
        mov     eax, [rbp-20]
        shr     eax, 9
        bt      eax, ecx
        jnc     .sum_next
        shl     ecx, 2
        mov     eax, [rbp-36]
        shl     eax, cl
        mov     ecx, eax
        call    sm_sum3_or
.sum_next:
        inc     dword [rbp-32]
        jmp     .sum_m
.sum_done:
        test    dword [rbp-20], TM_GLB
        jz      .so_done
        mov     ecx, [rbp-36]
        shl     ecx, 8
        call    sm_sum2_or
.so_done:
        test    dword [rbp-20], TM_LOCAL
        jz      .inside
        test    dword [rbp-24], TM_OUT
        jnz     .escapes
        test    dword [rbp-24], TM_LOCAL
        jnz     .inside                   ; E points into this frame
        ; a heap object: outside memory may reach it through a shared one
        mov     rcx, [rbp-16]
        mov     edx, -1
        call    sm_alias_roots
        mov     ecx, eax
        call    sm_alias_marks
        test    eax, TM_OUT | TM_HELD
        jz      .inside
.escapes:
        cmp     dword [sm_taint_report], 0
        je      .done                     ; an error: no marks to cascade
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-48]
        call    sm_escape_report
        jmp     .done
.inside:
        test    dword [rbp-24], TM_LOCAL
        jz      .handle
        ; the address of one local, and not only something that may be one?
        mov     rcx, [rbp-16]
        call    sm_each_place
        cmp     dword [rax+NA_KIND], N_ADDR
        jne     .any
        mov     rcx, [rax+NA_A]
        call    sm_taint_root
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .any
        test    dword [rax+NA_FLAGS], FL_GLOBAL
        jz      .handle
.any:
        xor     eax, eax
.each:
        cmp     eax, [sm_cur_nvar]
        jae     .handle
        cmp     eax, TAINT_SLOTS
        jae     .handle
        lea     rdx, [rel sm_taint]
        test    dword [rdx+rax*4], TM_ADDR
        jz      .next
        mov     [rbp-28], eax
        mov     ecx, eax
        mov     edx, [rbp-20]
        call    sm_led
        call    sm_alias_owe
        mov     eax, [rbp-28]
.next:
        inc     eax
        jmp     .each
.handle:
        mov     rcx, [rbp-16]
        mov     edx, [rbp-20]
        call    sm_taint_handle
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_handle(rcx = pointer expression stored through, edx = the stored
;   value's marks) -- every local that may reach the object written now leads
;   to the value: the variables the pointer was read from and all that share
;   with them.  A global-derived pointer needs nothing here: sm_taint_of
;   already reports it as OUT.
; ---------------------------------------------------------------------------
sm_taint_handle:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], edx
        mov     edx, -1
        call    sm_alias_roots
        cmp     eax, -1
        je      .done                     ; `new`, null: no variable to mark
        mov     ecx, eax
        mov     edx, [rbp-8]
        call    sm_led
        call    sm_alias_owe
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; Alias classes: a union-find over the variables of one function.  Two locals
; are in one class when a value holding pointers passed from one to the other,
; in either direction, directly or through memory: so they may reach the same
; object.  Flow-insensitive and field-insensitive, like the marks.
; sm_alias_find(ecx = vid) -> eax = the class's root  (leaf; uses rax, rdx)
; ---------------------------------------------------------------------------
sm_alias_find:
        mov     eax, ecx
        lea     rdx, [rel sm_alias]
.up:
        cmp     ax, [rdx+rax*2]
        je      .done
        push    rcx                       ; path halving
        movzx   ecx, word [rdx+rax*2]
        movzx   ecx, word [rdx+rcx*2]
        mov     [rdx+rax*2], cx
        mov     eax, ecx
        pop     rcx
        jmp     .up
.done:
        ret

; sm_alias_union(ecx = vid, edx = vid)
sm_alias_union:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        cmp     ecx, TAINT_SLOTS
        jae     .done
        cmp     edx, TAINT_SLOTS
        jae     .done
        mov     [rbp-8], edx
        call    sm_alias_find
        mov     [rbp-12], eax
        mov     ecx, [rbp-8]
        call    sm_alias_find
        cmp     eax, [rbp-12]
        je      .done
        lea     rdx, [rel sm_alias]
        mov     ecx, [rbp-12]
        mov     [rdx+rax*2], cx
        lea     rdx, [rel sm_alias_cls]
        mov     eax, [rdx+rax*4]
        or      [rdx+rcx*4], eax
        mov     dword [sm_taint_changed], 1
.done:
        leave
        ret

; sm_alias_owe(ecx = vid, edx = marks) -- every member of vid's class gets them
sm_alias_owe:
        cmp     ecx, TAINT_SLOTS
        jae     .done
        mov     r8d, edx
        call    sm_alias_find
        lea     rdx, [rel sm_alias_cls]
        or      [rdx+rax*4], r8d
.done:
        ret

; sm_alias_spread() -- hand each variable what its class is owed
sm_alias_spread:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     dword [rbp-8], 0
.var:
        mov     ecx, [rbp-8]
        cmp     ecx, [sm_cur_nvar]
        jae     .done
        cmp     ecx, TAINT_SLOTS
        jae     .done
        call    sm_alias_find
        lea     rdx, [rel sm_alias_cls]
        mov     edx, [rdx+rax*4]
        test    edx, edx
        jz      .next
        mov     ecx, [rbp-8]
        call    sm_taint_or
.next:
        inc     dword [rbp-8]
        jmp     .var
.done:
        leave
        ret

; sm_alias_marks(ecx = vid or -1) -> eax = the marks of its whole class
sm_alias_marks:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     dword [rbp-8], 0          ; marks
        cmp     ecx, TAINT_SLOTS
        jae     .done
        call    sm_alias_find
        mov     [rbp-12], eax
        mov     dword [rbp-16], 0         ; vid
.var:
        mov     ecx, [rbp-16]
        cmp     ecx, [sm_cur_nvar]
        jae     .done
        cmp     ecx, TAINT_SLOTS
        jae     .done
        call    sm_alias_find
        cmp     eax, [rbp-12]
        jne     .next
        mov     ecx, [rbp-16]
        lea     rdx, [rel sm_taint]
        mov     eax, [rdx+rcx*4]
        or      [rbp-8], eax
.next:
        inc     dword [rbp-16]
        jmp     .var
.done:
        mov     eax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_alias_roots(rcx = expression, edx = vid or -1) -> eax = vid or -1
;   Finds the local variables the expression's value may be read from, through
;   members, elements, derefs and `&`, both sides of an assignment, and the
;   arguments a call's result may come from.  They are all put in one class
;   with the vid given; the result is a member of it.  A global sets
;   sm_alias_glb.
; ---------------------------------------------------------------------------
sm_alias_roots:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-16], edx
.strip:
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_MEMBER
        je      .up
        cmp     eax, N_INDEX
        je      .up
        cmp     eax, N_DEREF
        je      .up
        cmp     eax, N_ADDR
        je      .up
        cmp     eax, N_ASSIGN
        je      .assign
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .array
        cmp     eax, N_IDENT
        jne     .done                     ; `new`, null
        test    dword [rcx+NA_FLAGS], FL_GLOBAL
        jz      .local
        mov     dword [sm_alias_glb], 1
        jmp     .done
.local:
        mov     eax, [rcx+NA_VID]
        cmp     dword [rbp-16], -1
        je      .first
        mov     ecx, [rbp-16]
        mov     edx, eax
        call    sm_alias_union
        jmp     .done
.first:
        mov     [rbp-16], eax
        jmp     .done
.up:
        mov     rcx, [rcx+NA_A]
        jmp     .strip
.assign:
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        mov     edx, [rbp-16]
        call    sm_alias_roots
        mov     [rbp-16], eax
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        jmp     .strip
.array:
        mov     rax, [rcx+NA_B]
        mov     [rbp-8], rax
.value:
        mov     rcx, [rbp-8]
        test    rcx, rcx
        jz      .done
        mov     edx, [rbp-16]
        call    sm_alias_roots
        mov     [rbp-16], eax
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        jmp     .value
.call:
        mov     dword [rbp-20], 15        ; no record: any argument
        mov     rax, [rcx+NA_E]
        test    rax, rax
        jz      .args
        mov     eax, [rax+F_SUM2]
        mov     edx, eax
        shr     edx, 12
        or      eax, edx
        shr     edx, 4
        or      eax, edx
        mov     [rbp-20], eax
.args:
        mov     rax, [rcx+NA_B]
        mov     [rbp-8], rax
        mov     dword [rbp-24], 0
.arg:
        mov     rcx, [rbp-8]
        test    rcx, rcx
        jz      .done
        mov     eax, [rbp-24]
        and     eax, 3
        bt      dword [rbp-20], eax
        jnc     .next
        mov     edx, [rbp-16]
        call    sm_alias_roots
        mov     [rbp-16], eax
.next:
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        inc     dword [rbp-24]
        jmp     .arg
.done:
        mov     eax, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_alias_assign(rcx = `place = value`) -- join the classes of what is written
;   to and what is written
; ---------------------------------------------------------------------------
sm_alias_assign:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_B]
        mov     ecx, [rcx+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        call    sm_taint_root
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .through
        xor     ecx, ecx                  ; a variable, or a part of one
        mov     rdx, rax
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
        jmp     .store
.through:
        mov     rcx, [rax+NA_A]           ; `*E = v`: E is what is written to
        mov     rdx, rcx
        mov     ecx, 1
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
.store:
        mov     [rbp-16], ecx             ; through a pointer?
        mov     [rbp-24], rdx             ; the place
        mov     [rbp-32], rax             ; the value
        mov     dword [sm_alias_glb], 0
        mov     rcx, rdx
        mov     edx, -1
        call    sm_alias_roots
        mov     [rbp-36], eax
        mov     eax, [sm_alias_glb]
        mov     [rbp-40], eax             ; the place is in global memory
        mov     rcx, [rbp-32]
        mov     edx, [rbp-36]
        call    sm_alias_roots
        mov     [rbp-36], eax
        cmp     eax, -1
        je      .done
        cmp     dword [rbp-16], 0
        je      .global
        mov     rcx, [rbp-24]
        call    sm_taint_of
        test    eax, TM_GLB
        jz      .edges
        mov     dword [rbp-40], 1
.edges:
        mov     ecx, [rbp-36]
        call    sm_alias_params
.global:
        cmp     dword [rbp-40], 0
        je      .done
        mov     ecx, [rbp-36]
        mov     edx, TM_HELD
        call    sm_taint_or
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_alias_held(rcx = first parameter) -- a parameter whose class has something
;   in global memory: what the caller passed may now lead there too (the same
;   summary bit as storing a global into its referent)
; ---------------------------------------------------------------------------
sm_alias_held:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     dword [rbp-12], 0         ; parameter
.param:
        mov     rax, [rbp-8]
        test    rax, rax
        jz      .done
        mov     ecx, [rax+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jz      .next
        mov     rax, [rbp-8]
        mov     ecx, [rax+NA_VID]
        call    sm_alias_marks
        test    eax, TM_HELD
        jz      .next
        mov     ecx, [rbp-12]
        and     ecx, 3
        add     ecx, 8
        mov     eax, 1
        shl     eax, cl
        mov     ecx, eax
        call    sm_sum2_or
.next:
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        inc     dword [rbp-12]
        jmp     .param
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_alias_params(ecx = vid) -- after a store through a pointer: parameters in
;   one class may now reach a common object.  Summary bit 24 + pair, so that a
;   caller joins the two arguments' classes; it stores nothing.
; ---------------------------------------------------------------------------
sm_alias_params:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    sm_alias_marks
        mov     ecx, eax
        call    sm_params_in
        mov     [rbp-8], eax              ; parameters in the class
        mov     dword [rbp-12], 0         ; pair
.pair:
        mov     eax, [rbp-12]
        cmp     eax, 6
        jae     .done
        lea     rdx, [rel sm_pairs]
        movzx   ecx, byte [rdx+rax]       ; the two parameters' bits
        mov     edx, [rbp-8]
        and     edx, ecx
        cmp     edx, ecx
        jne     .next
        lea     ecx, [rax+24]
        mov     eax, 1
        shl     eax, cl
        mov     ecx, eax
        call    sm_sum_or
.next:
        inc     dword [rbp-12]
        jmp     .pair
.done:
        ; two of one group cannot be told from one: assume two
        mov     rax, [sm_curF]
        test    rax, rax
        jz      .out
        cmp     dword [rax+F_NPARAM], 4
        jbe     .out
        mov     ecx, [rbp-8]
        shl     ecx, 4
        call    sm_sum_or
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_alias_args(rcx = argument, rdx = argument) -- what a callee may have
;   linked: one class for both, held if either is global memory
; ---------------------------------------------------------------------------
sm_alias_args:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        test    rcx, rcx
        jz      .done
        test    rdx, rdx
        jz      .done
        mov     [rbp-8], rdx
        mov     dword [sm_alias_glb], 0
        mov     edx, -1
        call    sm_alias_roots
        mov     rcx, [rbp-8]
        mov     edx, eax
        call    sm_alias_roots
        cmp     eax, -1
        je      .done
        mov     [rbp-12], eax
        mov     ecx, eax
        call    sm_alias_params
        cmp     dword [sm_alias_glb], 0
        je      .done
        mov     ecx, [rbp-12]
        mov     edx, TM_HELD
        call    sm_taint_or
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_taint_call(rcx = call node) -- apply the callee's summary to its arguments:
;   * a local's address bound to a parameter the callee stores in a global is
;     E0120 at the argument, and so for one stored through another argument
;     that is itself OUT
;   * an argument the callee stores into another argument's referent is a
;     store through that argument
;   * a caller parameter passed on to a leaking parameter leaks too
; A summary bit is that of a group: it counts for argument i, i+4, i+8, ...
; ---------------------------------------------------------------------------
%define TC_ARG(i)  qword [rbp-208+i*8]
%define TC_MARK(i) dword [rbp-272+i*4]
sm_taint_call:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 320
        mov     [rbp-8], rcx
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .done                     ; io.print and friends
        mov     rax, [rcx+NA_E]
        test    rax, rax
        jz      .done
        mov     edx, [rax+F_SUM2]
        and     edx, 0F00h                ; stores of global values
        mov     [rbp-36], edx
        mov     ecx, [rax+F_SUM3]
        mov     [rbp-48], ecx             ; what is done with values read through one
        or      edx, ecx
        mov     eax, [rax+F_SUM]
        mov     [rbp-32], eax
        or      eax, edx
        jz      .done                     ; the callee stores nothing
        mov     dword [rbp-28], 0         ; how many
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
.count:
        test    rax, rax
        jz      .counted
        cmp     dword [rbp-28], MAX_PARAMS
        jae     .counted
        inc     dword [rbp-28]
        mov     rax, [rax+NA_NEXT]
        jmp     .count
.counted:
        ; the arguments and their marks. One without a pointer is left out where
        ; it may share its group with one that has some
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
        mov     [rbp-16], rax
        mov     dword [rbp-20], 0
.arg:
        mov     ecx, [rbp-20]
        cmp     ecx, [rbp-28]
        jae     .have_args
        mov     rax, [rbp-16]
        mov     TC_ARG(rcx), rax
        mov     TC_MARK(rcx), 0
        cmp     dword [rbp-28], 4
        jbe     .arg_marks
        mov     ecx, [rax+NA_TTYPE]
        xor     edx, edx
        call    sm_has_ptr
        test    eax, eax
        jnz     .arg_marks
        mov     ecx, [rbp-20]
        mov     TC_ARG(rcx), 0
        jmp     .arg_next
.arg_marks:
        mov     rcx, [rbp-16]
        call    sm_taint_of
        mov     ecx, [rbp-20]
        mov     TC_MARK(rcx), eax
.arg_next:
        inc     dword [rbp-20]
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-16], rax
        jmp     .arg
.have_args:
        mov     dword [rbp-40], 0         ; pair
.linked:
        mov     ecx, [rbp-40]
        cmp     ecx, 6
        jae     .linked_done
        lea     eax, [rcx+24]
        bt      dword [rbp-32], eax
        jnc     .linked_next
        lea     rdx, [rel sm_pairs]
        movzx   eax, byte [rdx+rcx]
        bsf     ecx, eax
        bsr     eax, eax
        mov     [rbp-20], ecx             ; one of the first group
        mov     [rbp-44], eax
.linked_i:
        mov     eax, [rbp-20]
        cmp     eax, [rbp-28]
        jae     .linked_next
        mov     eax, [rbp-44]
        mov     [rbp-24], eax             ; and one of the second
.linked_j:
        mov     eax, [rbp-24]
        cmp     eax, [rbp-28]
        jae     .linked_inext
        mov     rdx, TC_ARG(rax)
        mov     ecx, [rbp-20]
        mov     rcx, TC_ARG(rcx)
        call    sm_alias_args
        add     dword [rbp-24], 4
        jmp     .linked_j
.linked_inext:
        add     dword [rbp-20], 4
        jmp     .linked_i
.linked_next:
        inc     dword [rbp-40]
        jmp     .linked
.linked_done:
        mov     dword [rbp-20], 0         ; two of one group
.group_i:
        mov     ecx, [rbp-20]
        cmp     ecx, [rbp-28]
        jae     .grouped
        lea     eax, [rcx+4]
        mov     [rbp-24], eax
        and     ecx, 3
        add     ecx, 4
        bt      dword [rbp-32], ecx
        jnc     .group_next
.group_j:
        mov     eax, [rbp-24]
        cmp     eax, [rbp-28]
        jae     .group_next
        mov     rdx, TC_ARG(rax)
        mov     ecx, [rbp-20]
        mov     rcx, TC_ARG(rcx)
        call    sm_alias_args
        add     dword [rbp-24], 4
        jmp     .group_j
.group_next:
        inc     dword [rbp-20]
        jmp     .group_i
.grouped:
        mov     dword [rbp-20], 0         ; i
.leak:
        mov     ecx, [rbp-20]
        cmp     ecx, [rbp-28]
        jae     .stores
        mov     rax, TC_ARG(rcx)
        test    rax, rax
        jz      .leak_next
        mov     eax, ecx
        and     ecx, 3
        mov     dword [rbp-52], 0
        lea     edx, [rcx+16]
        bt      dword [rbp-48], edx
        jc      .leak_read
        bt      dword [rbp-32], ecx
        jnc     .leak_next
        jmp     .leak_value
.leak_read:
        mov     rcx, TC_ARG(rax)          ; or something read through it
        call    sm_reach_of
        mov     [rbp-52], eax
        mov     eax, [rbp-20]
        mov     ecx, eax
        and     ecx, 3
        bt      dword [rbp-32], ecx
        jnc     .leak_kept
.leak_value:
        mov     eax, [rbp-20]
        mov     eax, TC_MARK(rax)
        or      [rbp-52], eax
.leak_kept:
        mov     ecx, [rbp-20]
        mov     rcx, TC_ARG(rcx)          ; the callee keeps it in a global
        mov     edx, -1
        call    sm_alias_roots
        cmp     eax, -1
        je      .leak_marks
        mov     ecx, eax
        mov     edx, TM_HELD
        call    sm_taint_or
.leak_marks:
        mov     ecx, [rbp-52]
        call    sm_taint_leak             ; our own parameters passed on leak
        test    dword [rbp-52], TM_LOCAL
        jz      .leak_next
        cmp     dword [sm_taint_report], 0
        je      .leak_next
        mov     ecx, [rbp-20]
        mov     rcx, TC_ARG(rcx)
        lea     rdx, [rel t_esc_callee_g]
        call    sm_escape_report
.leak_next:
        inc     dword [rbp-20]
        jmp     .leak
.stores:
        mov     dword [rbp-20], 0         ; i
.s_i:
        mov     eax, [rbp-20]
        cmp     eax, [rbp-28]
        jae     .storeout
        mov     dword [rbp-24], 0         ; j
.s_j:
        mov     ecx, [rbp-24]
        cmp     ecx, [rbp-28]
        jae     .s_inext
        and     ecx, 3
        mov     eax, [rbp-20]
        and     eax, 3
        lea     eax, [rcx+rax*4]
        mov     [rbp-56], eax
        bt      dword [rbp-48], eax
        jc      .s_stored
        add     eax, 8
        bt      dword [rbp-32], eax
        jnc     .s_jnext
.s_stored:
        ; argument i goes into argument j's referent: one class from here on
        mov     eax, [rbp-24]
        mov     rdx, TC_ARG(rax)
        mov     eax, [rbp-20]
        mov     rcx, TC_ARG(rax)
        call    sm_alias_args
        mov     eax, [rbp-20]
        cmp     TC_ARG(rax), 0
        je      .s_jnext
        mov     ecx, [rbp-24]
        cmp     TC_ARG(rcx), 0
        je      .s_jnext
        mov     dword [rbp-52], 0
        mov     ecx, [rbp-56]
        bt      dword [rbp-48], ecx
        jnc     .s_value
        mov     rcx, TC_ARG(rax)          ; something read through it
        call    sm_reach_of
        mov     [rbp-52], eax
.s_value:
        mov     eax, [rbp-20]
        mov     ecx, [rbp-56]
        add     ecx, 8
        bt      dword [rbp-32], ecx
        jnc     .s_marks
        mov     ecx, TC_MARK(rax)
        or      [rbp-52], ecx
.s_marks:
        mov     r8d, [rbp-52]
        test    r8d, r8d
        jz      .s_jnext
        mov     rcx, TC_ARG(rax)          ; the value's argument
        mov     eax, [rbp-24]
        mov     rdx, TC_ARG(rax)          ; the pointer's argument
        lea     r9, [rel t_esc_callee_t]
        call    sm_taint_store
.s_jnext:
        inc     dword [rbp-24]
        jmp     .s_j
.s_inext:
        inc     dword [rbp-20]
        jmp     .s_i
.storeout:
        mov     dword [rbp-24], 0         ; j
.so_j:
        mov     ecx, [rbp-24]
        cmp     ecx, [rbp-28]
        jae     .done
        and     ecx, 3
        add     ecx, 8
        bt      dword [rbp-36], ecx
        jnc     .so_jnext
        mov     ecx, [rbp-24]
        mov     rcx, TC_ARG(rcx)
        test    rcx, rcx
        jz      .so_jnext
        mov     rdx, rcx
        mov     r8d, TM_OUT | TM_GLB
        lea     r9, [rel t_esc_callee_t]
        call    sm_taint_store
.so_jnext:
        inc     dword [rbp-24]
        jmp     .so_j
.done:
        leave
        ret
; ===========================================================================
; AST depth check (E0203): left-deep chains (a+b+c+...) and deep nesting cost
; one recursion level per node in sema and codegen, so a tree deeper than
; SM_DEPTH_MAX nodes could overflow the 1 MiB stack. The parser bounds its own
; nesting (PS_NEST_MAX); this walk bounds what it cannot see.
; ===========================================================================
%define SM_DEPTH_MAX 1000
%define STR_MAX 16384                   ; must match strtab in codegen.asm

; sm_depth_check(rcx = program node) -> eax = errors reported
sm_depth_check:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        xor     r12d, r12d
        mov     dword [sm_nstr], 0
        mov     rbx, [rcx+NA_A]
.decl:
        test    rbx, rbx
        jz      .out
        mov     rcx, rbx
        mov     edx, 1
        call    sm_depth_walk
        add     r12d, eax
        mov     rbx, [rbx+NA_NEXT]
        jmp     .decl
.out:
        mov     eax, r12d
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; sm_depth_walk(rcx = node, edx = its depth) -> eax = 1 once reported
sm_depth_walk:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-12], edx
        mov     [rbp-24], rbx
        xor     eax, eax
        test    rcx, rcx
        jz      .out
        cmp     edx, SM_DEPTH_MAX
        jbe     .go
        lea     rcx, [rel t_too_deep]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_LIMIT
        call    err_node
        mov     eax, 1
        jmp     .out
.go:
        mov     rcx, [rbp-8]
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BLOCK
        je      .list_a
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .list_b
        cmp     eax, N_FN
        je      .only_c
        cmp     eax, N_VARDECL
        je      .only_c
        cmp     eax, N_RETURN
        je      .only_a
        cmp     eax, N_EXPRSTMT
        je      .only_a
        cmp     eax, N_DELETE
        je      .only_a
        cmp     eax, N_UNOP
        je      .only_a
        cmp     eax, N_INCDEC
        je      .only_a
        cmp     eax, N_MEMBER
        je      .only_a
        cmp     eax, N_ADDR
        je      .only_a
        cmp     eax, N_DEREF
        je      .only_a
        cmp     eax, N_BINOP
        je      .a_b
        cmp     eax, N_INDEX
        je      .a_b
        cmp     eax, N_ASSIGN
        je      .a_b
        cmp     eax, N_WHILE
        je      .a_b
        cmp     eax, N_IF
        je      .a_b_c
        cmp     eax, N_FOR
        je      .a_b_c_d
        cmp     eax, N_SWITCH
        je      .switch
        cmp     eax, N_STRUCT
        je      .struct
        cmp     eax, N_FIELD
        je      .text                     ; the name of a value of an enum
        cmp     eax, N_STRLIT
        jne     .leaf
.text:
        ; the code generator keeps one table entry per literal (STR_MAX)
        inc     dword [sm_nstr]
        cmp     dword [sm_nstr], STR_MAX + 1
        jne     .leaf
        lea     rcx, [rel t_many_strs]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_LIMIT
        call    err_node
        mov     eax, 1
        jmp     .out
.leaf:
        xor     eax, eax
        jmp     .out
.struct:
        mov     rcx, [rbp-8]
        test    dword [rcx+NA_FLAGS], FL_ENUM
        jz      .leaf
        mov     rbx, [rcx+NA_C]
        jmp     .list
; every case, and every value of one, will be an `if` in the one before
.switch:
        mov     rcx, [rbp-8]
        mov     rbx, [rcx+NA_B]
        mov     eax, [rbp-12]
        inc     eax
        mov     [rbp-28], eax
.sw_case:
        test    rbx, rbx
        jz      .only_a
        mov     rcx, [rbx+NA_B]
        mov     edx, [rbp-28]
        mov     [rbp-44], edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
        mov     rax, [rbx+NA_A]
        mov     [rbp-40], rax
.sw_value:
        mov     rcx, [rbp-40]
        test    rcx, rcx
        jz      .sw_next
        mov     edx, [rbp-44]
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
        mov     rcx, [rbp-40]
        mov     rcx, [rcx+NA_NEXT]
        mov     [rbp-40], rcx
        inc     dword [rbp-44]
        jmp     .sw_value
.sw_next:
        inc     dword [rbp-28]
        mov     rbx, [rbx+NA_NEXT]
        jmp     .sw_case
.a_b_c_d:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_D]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
.a_b_c:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_C]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
.a_b:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
.only_a:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        jmp     .out
.only_c:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_C]
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        jmp     .out
.list_a:
        mov     rcx, [rbp-8]
        mov     rbx, [rcx+NA_A]
        jmp     .list
; `a.f(b)`: a, then the arguments
.call:
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_MEMBER
        jne     .list_b
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        je      .list_b
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
.list_b:
        mov     rcx, [rbp-8]
        mov     rbx, [rcx+NA_B]
.list:
        test    rbx, rbx
        jz      .none
        mov     rcx, rbx
        mov     edx, [rbp-12]
        inc     edx
        call    sm_depth_walk
        test    eax, eax
        jnz     .out
        mov     rbx, [rbx+NA_NEXT]
        jmp     .list
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_mismatch_code(ecx = target, edx = source, r8d = otherwise) -> eax
;   null where a non-pointer is needed is E0122; any other mismatch that
;   involves a pointer is E0115.
; ---------------------------------------------------------------------------
sm_mismatch_code:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-4], ecx
        mov     [rbp-8], edx
        mov     [rbp-12], r8d
        call    ty_kind
        cmp     eax, TY_PTR
        je      .ptr
        cmp     dword [rbp-8], TY_NULL
        je      .null
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_PTR
        je      .ptr
        mov     eax, [rbp-12]
        leave
        ret
.null:
        mov     eax, E_NULL
        leave
        ret
.ptr:
        mov     eax, E_PTRTYPE
        leave
        ret

; ---------------------------------------------------------------------------
; `+` and `+=` with text on one side become calls of the runtime here, so that the
; passes behind sema see nothing new. A program without them has no trace of these
; functions. The same as text_fn() and its neighbours in selfhost/40_sema.ast.
; ---------------------------------------------------------------------------
; sm_has_text(ecx = type) -> eax = 1 for what io.print can write
sm_has_text:
        xor     eax, eax
        cmp     ecx, TY_STRING
        je      .yes
        cmp     ecx, TY_INT
        je      .yes
        cmp     ecx, TY_FLOAT
        je      .yes
        cmp     ecx, TY_BOOL
        je      .yes
        cmp     ecx, TY_CHAR
        je      .yes
        call    ty_kind
        cmp     eax, TY_ENUM
        mov     eax, 0
        jne     .r
.yes:
        mov     eax, 1
.r:
        ret

; sm_node_at(rcx = node) -> rax = a new empty one at its place in the source
sm_node_at:
        push    rbx
        sub     rsp, 32
        mov     rbx, rcx
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     rcx, [ast_all]
        mov     [rax+NA_ALL], rcx
        mov     [ast_all], rax
        mov     ecx, [rbx+NA_LINE]
        mov     [rax+NA_LINE], ecx
        mov     ecx, [rbx+NA_COL]
        mov     [rax+NA_COL], ecx
        mov     ecx, [rbx+NA_SPAN]
        mov     [rax+NA_SPAN], ecx
        add     rsp, 32
        pop     rbx
        ret

; sm_as_text(rcx = checked expression) -> rax = one of type String
sm_as_text:
        mov     edx, TF_INT
        mov     eax, [rcx+NA_TTYPE]
        cmp     eax, TY_STRING
        jne     .convert
        mov     rax, rcx
        ret
.convert:
        cmp     eax, TY_NULL
        ja      .enum
        cmp     eax, TY_INT
        je      .which
        mov     edx, TF_FLOAT
        cmp     eax, TY_FLOAT
        je      .which
        mov     edx, TF_BOOL
        cmp     eax, TY_BOOL
        je      .which
        mov     edx, TF_CHAR
.which:
        push    rbx
        sub     rsp, 48
        mov     rbx, rcx
        mov     [rsp+40], rdx
        call    sm_node_at
        mov     rcx, rax
        mov     rdx, [rsp+40]
        mov     r8, rbx
        xor     r9d, r9d
        call    sm_text_call
        add     rsp, 48
        pop     rbx
        ret

; an enum: a call of the function sm_enum_text made
.enum:
        push    rbx
        push    rsi
        sub     rsp, 40
        mov     rbx, rcx
        mov     qword [rbx+NA_NEXT], 0
        call    sm_node_at
        mov     rsi, rax
        mov     dword [rsi+NA_KIND], N_CALL
        mov     [rsi+NA_B], rbx
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     rax, [rax+ST_TEXT]
        mov     [rsi+NA_A], rax
        mov     rcx, [rax+NA_B]
        mov     edx, [rax+NA_LEN]
        call    sm_lookup_fn
        mov     ecx, TY_STRING
        test    rax, rax
        jnz     .enum_known
        mov     ecx, TY_ERROR             ; reported: there are too many functions
.enum_known:
        mov     [rsi+NA_E], rax
        mov     [rsi+NA_TTYPE], ecx
        mov     rax, rsi
        add     rsp, 40
        pop     rsi
        pop     rbx
        ret

; sm_text_call(rcx = node, edx = TF_*, r8, r9 = arguments, r9 may be 0) -> rax = the
; node, which is that call now
sm_text_call:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     rbx, rcx
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        mov     [rbp-32], r9
        call    sm_text_fn
        test    rax, rax
        jz      .full
        mov     [rbx+NA_E], rax
        mov     [rbx+NA_A], rdx
        mov     dword [rbx+NA_KIND], N_CALL
        mov     dword [rbx+NA_OP], 0
        mov     dword [rbx+NA_D], 0
        mov     rcx, [rbp-24]
        mov     rdx, [rbp-32]
        mov     [rcx+NA_NEXT], rdx
        mov     [rbx+NA_B], rcx
        mov     dword [rbx+NA_SLOT], 0
        mov     eax, [rbp-16]
        lea     rcx, [rel tf_rets]
        mov     eax, [rcx+rax*4]
        mov     [rbx+NA_TTYPE], eax
        jmp     .out
.full:
        mov     dword [rbx+NA_TTYPE], TY_ERROR
.out:
        mov     rax, rbx
        mov     rbx, [rbp-8]
        leave
        ret

; sm_tf_second(ecx = TF_*) -> eax = the type of its second argument, 0: there is none
sm_tf_second:
        lea     rax, [rel tf_second]
        mov     eax, [rax+rcx*4]
        test    eax, eax
        js      .text_ptr
        ret
.text_ptr:
        sub     rsp, 40
        mov     ecx, TY_STRING
        call    ty_ptr
        add     rsp, 40
        ret

; sm_text_fn(rcx = node for an error, edx = TF_*) -> rax = its entry, rdx = a name node
; for a call; rax = 0: reported that there is no room
sm_text_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     ebx, edx
        lea     r13, [rel sm_text_fns]
        mov     rax, rbx
        shl     rax, 4
        add     r13, rax
        mov     rax, [r13]
        mov     rdx, [r13+8]
        test    rax, rax
        jnz     .out
        cmp     qword [sm_nfunc], 8192
        jb      .room
        mov     [rbp-32], rcx
        lea     rcx, [rel t_many_fns]
        call    tail_str
        mov     rcx, [rbp-32]
        mov     edx, E_LIMIT
        call    err_node
        xor     eax, eax
        jmp     .out
.room:
        lea     rax, [rel tf_names]
        mov     rcx, [rax+rbx*8]
        mov     [rbp-40], rcx             ; the name
        mov     rax, [rax+rbx*8+8]
        sub     rax, rcx
        mov     [rbp-48], rax             ; its length
        ; the declaration, as the parser makes it, in front of the others
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     r12, rax
        mov     dword [r12+NA_KIND], N_FN
        mov     rcx, [rbp-40]
        mov     [r12+NA_A], rcx
        mov     ecx, [rbp-48]
        mov     [r12+NA_LEN], ecx
        lea     rax, [rel tf_rets]
        mov     eax, [rax+rbx*4]
        mov     [r12+NA_D], eax
        mov     dword [r12+NA_FLAGS], FL_EXTERN | FL_CHECKED
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     dword [rax+NA_KIND], N_BLOCK
        mov     [r12+NA_C], rax
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     dword [rax+NA_KIND], N_VARDECL
        lea     rcx, [rel tf_types]
        mov     ecx, [rcx+rbx*4]
        mov     [rax+NA_TTYPE], ecx
        mov     [r12+NA_B], rax
        lea     rcx, [rel tf_second]
        cmp     dword [rcx+rbx*4], 0
        je      .declared
        mov     ecx, NA_SIZE
        call    arena_alloc
        mov     dword [rax+NA_KIND], N_VARDECL
        mov     [rbp-56], rax
        mov     ecx, ebx
        call    sm_tf_second
        mov     ecx, eax
        mov     rax, [rbp-56]
        mov     [rax+NA_TTYPE], ecx
        mov     rcx, [r12+NA_B]
        mov     [rcx+NA_NEXT], rax
.declared:
        mov     rax, [sm_prog]
        mov     rcx, [rax+NA_A]
        mov     [r12+NA_NEXT], rcx
        mov     [rax+NA_A], r12
        ; its entry
        imul    rax, [sm_nfunc], FN_SIZE
        add     rax, [sm_fns]
        inc     qword [sm_nfunc]
        mov     [r13], rax
        mov     rcx, [rbp-40]
        mov     [rax+F_NAME], rcx
        mov     rcx, [rbp-48]
        mov     [rax+F_NLEN], rcx
        mov     [rax+F_NODE], r12
        mov     ecx, [r12+NA_D]
        mov     [rax+F_RET], ecx
        lea     rcx, [rel tf_types]
        mov     ecx, [rcx+rbx*4]
        mov     [rax+F_PTYPES], ecx
        mov     [rbp-56], rax
        mov     ecx, ebx
        call    sm_tf_second
        mov     ecx, eax
        mov     rax, [rbp-56]
        mov     [rax+F_PTYPES+4], ecx
        mov     dword [rax+F_NPARAM], 1
        test    ecx, ecx
        jz      .entered
        mov     dword [rax+F_NPARAM], 2
.entered:
        ; the name in a call: a node with its token
        mov     ecx, NA_SIZE + TK_SIZE
        call    arena_alloc
        mov     dword [rax+NA_KIND], N_IDENT
        lea     rdx, [rax+NA_SIZE]
        mov     [rax+NA_A], rdx
        mov     rcx, [rbp-40]
        mov     [rdx+TK_PTR], rcx
        mov     [rax+NA_B], rcx
        mov     ecx, [rbp-48]
        mov     [rdx+TK_LEN], ecx
        mov     [rax+NA_LEN], ecx
        mov     [r13+8], rax
        mov     rdx, rax
        mov     rax, [r13]
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_value_type(rcx = declaration node, edx = its written type) -> eax
;   A stored value (field, global, parameter, local, array element) cannot be
;   Void (E0121) or AnyType (E0300, no runtime type info yet), also as the
;   element of an array. Returns 1 when it reported.
; ---------------------------------------------------------------------------
sm_check_value_type:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-12], edx
.walk:
        mov     ecx, [rbp-12]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .base
        mov     ecx, [rbp-12]
        call    ty_elem
        mov     [rbp-12], eax
        jmp     .walk
.base:
        cmp     dword [rbp-12], TY_VOID
        je      .void
        cmp     dword [rbp-12], TY_ANY
        je      .any
        xor     eax, eax
        leave
        ret
.void:
        lea     rcx, [rel t_void_value]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_ALLOC
        call    err_node
        mov     eax, 1
        leave
        ret
.any:
        lea     rcx, [rel t_anytype]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_UNIMPL
        call    err_node
        mov     eax, 1
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_size(rcx = declaration node, edx = its type) -> eax = 1 when it
; reported a type over 16 MiB
; ---------------------------------------------------------------------------
sm_check_size:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     ecx, edx
        call    ty_too_big
        test    eax, eax
        jz      .out
        lea     rcx, [rel t_type_big]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_LIMIT
        call    err_node
        mov     eax, 1
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_pointee(rcx = declaration node, edx = its written type)
;   Rejects Ptr[Void] and Ptr[AnyType] at any depth. -> eax = 1 when it reported.
; ---------------------------------------------------------------------------
sm_check_pointee:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-12], edx
.walk:
        mov     ecx, [rbp-12]
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .down
        cmp     eax, TY_PTR
        jne     .done
        mov     ecx, [rbp-12]
        call    ty_elem
        cmp     eax, TY_VOID
        je      .bad
        cmp     eax, TY_ANY
        je      .bad
.down:
        mov     ecx, [rbp-12]
        call    ty_elem
        mov     [rbp-12], eax
        jmp     .walk
.bad:
        lea     rcx, [rel t_bad_pointee]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_ALLOC
        call    err_node
        mov     eax, 1
        leave
        ret
.done:
        xor     eax, eax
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
        cmp     dword [rcx+NA_KIND], N_DEREF
        je      .deref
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
        mov     ecx, [rax+L_VID]
        mov     [r12+NA_VID], ecx
        mov     ecx, [rax+L_FLAGS]
        and     ecx, FL_CONST | FL_BYREF
        or      [r12+NA_FLAGS], ecx
        mov     dword [rax+L_USED], 1
        mov     ecx, [rax+L_VID]
        lea     rdx, [rel sm_vused]
        mov     byte [rdx+rcx], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .out
.glob:
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    sm_lookup_global
        test    rax, rax
        jz      .maybe_bad
        mov     ecx, [rax+G_TYPE]
        mov     [r12+NA_TTYPE], ecx
        mov     ecx, [rax+G_FLAGS]
        and     ecx, FL_CONST
        or      [r12+NA_FLAGS], ecx
        or      dword [r12+NA_FLAGS], FL_GLOBAL
        mov     dword [rax+G_USED], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .out
.maybe_bad:
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    mod_bad_name              ; already reported
        test    eax, eax
        jz      .bad
        mov     eax, TY_ERROR
        jmp     .out
.member:
        mov     rcx, [rbp-24]
        call    sm_member
        jmp     .temp_check
.index:
        mov     rcx, [rbp-24]
        call    sm_index
.temp_check:
        ; a field or element of a returned value is not a place to write
        cmp     eax, TY_ERROR
        je      .out
        mov     ebx, eax
        mov     rcx, [rbp-24]
        call    sm_place_root
        cmp     dword [rax+NA_KIND], N_CALL
        je      .no_address
        cmp     dword [rax+NA_KIND], N_ARRAY
        je      .no_address
        cmp     dword [rax+NA_KIND], N_INTLIT
        je      .no_address               ; a value of an enum
        mov     eax, ebx
        jmp     .out
.deref:
        mov     rcx, [rbp-24]
        call    sm_deref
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
        cmp     eax, N_ARRAY
        je      .not_place
        cmp     eax, N_ASSIGN
        je      .not_place
        cmp     eax, N_INCDEC
        je      .not_place
        cmp     eax, N_NULL
        je      .not_place
        cmp     eax, N_ADDR
        je      .not_place
        cmp     eax, N_NEW
        je      .not_place
        mov     ecx, eax
        call    dg_ice_node
.not_place:
        ; what is wrong inside it comes first, and what it names is used
        mov     rcx, [rbp-24]
        call    check_expr
        cmp     eax, TY_ERROR
        je      .out
.no_address:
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
