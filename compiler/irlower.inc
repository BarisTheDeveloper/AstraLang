; ============================================================================
;  compiler/irlower.inc -- shared definitions of the AST-to-IR lowering
; ============================================================================

%ifndef IRLOWER_INC
%define IRLOWER_INC

%define LOW_OK          0
%define LOW_ITEM        1       ; a top-level item of an unknown kind
%define LOW_TYPE        2       ; a type the tree should not have here
%define LOW_STMT        3
%define LOW_EXPR        4
%define LOW_NORETURN    5       ; not produced: falling off the end returns zero
%define LOW_UNREACHABLE 6       ; not produced: dead code is lowered
%define LOW_BUILD       7       ; an IR or type table limit
%define LOW_VERIFY      8       ; ir_verify rejected the result
%define LOW_INTERNAL    9       ; the tree lacks what sema should have set
%define LOW_LOOP        10      ; `break` or `continue` outside a loop
%define LOW_LAST        10

; An IR value is one qword: operand kind (IRK_CONST or IRK_VALUE) in the high
; dword, index in the low one. A value saved across a block split is marked
; with a kind of its own and the index of the local that holds it.
%define IRK_HELD        0x100

%macro PROLOG 1
        push    rbp
        mov     rbp, rsp
        sub     rsp, %1
%endmacro

; record failure %1 at node %2 (or 0) and leave the whole lowering
%macro FAIL_AT 2
        mov     rdx, %2
        mov     ecx, %1
        jmp     irl_fail
%endmacro

; a builder call returned -1: ir_status says which limit
%macro BUILT 0
        cmp     eax, -1
        je      irl_build_fail
%endmacro

%endif
