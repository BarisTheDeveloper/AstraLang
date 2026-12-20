; ============================================================================
;  compiler/irlower.inc -- result codes of the AST-to-IR lowering
; ============================================================================

%ifndef IRLOWER_INC
%define IRLOWER_INC

%define LOW_OK          0
%define LOW_ITEM        1       ; a top-level item that is not a function
%define LOW_TYPE        2       ; a type other than Int or Bool
%define LOW_STMT        3
%define LOW_EXPR        4
%define LOW_NORETURN    5       ; the body does not end in `return e;`
%define LOW_UNREACHABLE 6       ; a statement after `return`
%define LOW_BUILD       7       ; an IR table limit
%define LOW_VERIFY      8       ; ir_verify rejected the result
%define LOW_INTERNAL    9       ; the tree lacks what sema should have set
%define LOW_LOOP        10      ; `break` or `continue` outside a loop
%define LOW_LAST        10

%endif
