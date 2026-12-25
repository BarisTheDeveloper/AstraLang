; ===========================================================================
;  compiler/type.asm -- type table for Astra
;
;  Primitive type ids keep their historical numeric values (TY_INT = 1 ...)
;  because they are registered at those exact indices, so existing code that
;  does `cmp dword [node+NA_TTYPE], TY_INT` keeps working unchanged.
;
;  Composite types (structs, arrays, pointers) are additional entries that
;  carry an element type, a length and a byte size.
;
;  Descriptor layout (32 bytes):
;     +0  kind      (i32)  TY_INT .. TY_ERROR, TY_STRUCT, TY_ARRAY, TY_PTR
;     +4  elem      (i32)  element type index (array / pointer)
;     +8  len       (i32)  element count (array)
;     +12 size      (i32)  total bytes
;     +16 structid  (i32)  index into the struct table (struct only)
; ===========================================================================

bits 64
default rel

%include "astra.inc"

global ty_init
global ty_add
global ty_find
global ty_kind
global ty_size
global ty_elem
global ty_len
global ty_sid
global ty_eq
global ty_is_agg
global ty_ptr
global ty_array
global ty_struct
global ty_named
global ty_fixup_named
global ty_recount_arrays
global ty_total
global ty_overflow, ty_limit
global ty_too_big
global ty_erase, ty_erased

section .data
ty_count:   dq 0
; 0 = fine, 1 = the table filled up and nobody has reported it yet, 2 = reported
ty_overflow: dd 0
ty_limit:    dd TY_MAX

; primitives, registered in id order so index == TY_*
ty_prims:
        dd TY_UNKNOWN, 0
        dd TY_INT,     8
        dd TY_FLOAT,   8
        dd TY_BOOL,    8
        dd TY_STRING,  8
        dd TY_CHAR,    8
        dd TY_VOID,    0
        dd TY_ANY,     0
        dd TY_ERROR,   0
        dd TY_NULL,    8
%define TY_PRIM_COUNT 10

section .bss
ty_tab:     resb TY_CAP * 32
ty_map:     resd TY_CAP                 ; ty_erase: type -> what it is from then on

section .text

; ---------------------------------------------------------------------------
; ty_init() -- wipe the table and register the ten primitives.
; ---------------------------------------------------------------------------
ty_init:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        mov     [rbp-16], r12

        lea     rdi, [rel ty_tab]
        xor     eax, eax
        mov     ecx, TY_CAP * 4           ; 32-byte entries / 8 bytes per stosq
        rep     stosq

        xor     ebx, ebx
        lea     r12, [rel ty_prims]
.loop:
        cmp     ebx, TY_PRIM_COUNT
        jae     .done
        mov     eax, ebx
        shl     eax, 5
        lea     rdi, [rel ty_tab]
        add     rdi, rax
        mov     eax, [r12]
        mov     [rdi], eax
        mov     eax, [r12+4]
        mov     [rdi+12], eax
        add     r12, 8
        inc     ebx
        jmp     .loop
.done:
        mov     qword [ty_count], TY_PRIM_COUNT
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_add(ecx = kind, edx = elem, r8d = len, r9d = size) -> eax = type index
; Returns TY_ERROR when the table is full.
; ---------------------------------------------------------------------------
ty_add:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     [rbp-24], r8d
        mov     [rbp-32], r9d

        mov     rax, [ty_count]
        cmp     eax, [rel ty_limit]     ; TY_MAX, or TY_CAP while lowering
        jae     .full

        mov     [rbp-40], rdi
        mov     r10, rax
        shl     rax, 5
        lea     rdi, [rel ty_tab]
        add     rdi, rax

        mov     ecx, [rbp-8]
        mov     [rdi], ecx
        mov     ecx, [rbp-16]
        mov     [rdi+4], ecx
        mov     ecx, [rbp-24]
        mov     [rdi+8], ecx
        mov     ecx, [rbp-32]
        mov     [rdi+12], ecx
        mov     dword [rdi+16], 0

        inc     qword [ty_count]
        mov     eax, r10d
        mov     rdi, [rbp-40]
        leave
        ret
.full:
        cmp     dword [ty_overflow], 0
        jne     .full_out
        mov     dword [ty_overflow], 1
.full_out:
        mov     eax, TY_ERROR
        leave
        ret

; ---------------------------------------------------------------------------
; ty_find(ecx = kind, edx = elem, r8d = len) -> eax = index or 0
; ---------------------------------------------------------------------------
ty_find:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], ecx
        mov     [rbp-32], edx
        mov     [rbp-40], r8d

        mov     ebx, TY_PRIM_COUNT
        lea     r12, [rel ty_tab]
        mov     eax, TY_PRIM_COUNT
        shl     eax, 5
        add     r12, rax
.loop:
        mov     rax, [ty_count]
        cmp     rbx, rax
        jae     .none
        mov     eax, [r12]
        cmp     eax, [rbp-24]
        jne     .next
        mov     eax, [r12+4]
        cmp     eax, [rbp-32]
        jne     .next
        mov     eax, [r12+8]
        cmp     eax, [rbp-40]
        jne     .next
        mov     eax, ebx
        jmp     .out
.next:
        add     r12, 32
        inc     ebx
        jmp     .loop
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_kind / ty_size / ty_elem / ty_len / ty_sid
;   ecx = type index, returns the field in eax (0 when out of range)
; ---------------------------------------------------------------------------
ty_kind:
        mov     eax, TY_ERROR
        cmp     ecx, TY_CAP
        jae     .out
        mov     eax, ecx
        shl     eax, 5
        lea     rdx, [rel ty_tab]
        add     rdx, rax
        mov     eax, [rdx]
.out:
        ret

ty_size:
        xor     eax, eax
        cmp     ecx, TY_CAP
        jae     .out
        mov     eax, ecx
        shl     eax, 5
        lea     rdx, [rel ty_tab]
        add     rdx, rax
        mov     eax, [rdx+12]
.out:
        ret

ty_elem:
        xor     eax, eax
        cmp     ecx, TY_CAP
        jae     .out
        mov     eax, ecx
        shl     eax, 5
        lea     rdx, [rel ty_tab]
        add     rdx, rax
        mov     eax, [rdx+4]
.out:
        ret

ty_len:
        xor     eax, eax
        cmp     ecx, TY_CAP
        jae     .out
        mov     eax, ecx
        shl     eax, 5
        lea     rdx, [rel ty_tab]
        add     rdx, rax
        mov     eax, [rdx+8]
.out:
        ret

ty_sid:
        xor     eax, eax
        cmp     ecx, TY_CAP
        jae     .out
        mov     eax, ecx
        shl     eax, 5
        lea     rdx, [rel ty_tab]
        add     rdx, rax
        mov     eax, [rdx+16]
.out:
        ret

; ---------------------------------------------------------------------------
; ty_eq(ecx = a, edx = b) -> eax = 1 when both describe the same type
; ---------------------------------------------------------------------------
ty_eq:
        cmp     ecx, edx
        je      .yes
        ; structural comparison for composites
        mov     eax, ecx
        cmp     eax, TY_CAP
        jae     .no
        mov     eax, edx
        cmp     eax, TY_CAP
        jae     .no
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        call    ty_kind
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, [rbp-24]
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     [rbp-32], eax
        mov     ecx, [rbp-16]
        call    ty_elem
        cmp     eax, [rbp-32]
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_len
        mov     [rbp-36], eax
        mov     ecx, [rbp-16]
        call    ty_len
        cmp     eax, [rbp-36]
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     [rbp-40], eax
        mov     ecx, [rbp-16]
        call    ty_sid
        cmp     eax, [rbp-40]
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
; ty_is_agg(ecx = type index) -> eax = 1 for struct/array (stored in memory)
; ---------------------------------------------------------------------------
ty_is_agg:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        mov     [rbp-8], ecx
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .yes
        cmp     eax, TY_ARRAY
        je      .yes
        xor     eax, eax
        leave
        ret
.yes:
        mov     eax, 1
        leave
        ret

; ---------------------------------------------------------------------------
; ty_ptr(ecx = elem) -> eax = pointer type index
; ---------------------------------------------------------------------------
ty_ptr:
        mov     eax, ecx
        cmp     ecx, TY_ERROR             ; of something already reported
        jne     .go
        ret
.go:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     ecx, TY_PTR
        mov     edx, [rbp-8]
        xor     r8d, r8d
        call    ty_find
        test    eax, eax
        jnz     .out
        mov     ecx, TY_PTR
        mov     edx, [rbp-8]
        xor     r8d, r8d
        mov     r9d, 8
        call    ty_add
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; ty_array(ecx = elem, edx = len) -> eax = array type index
; ---------------------------------------------------------------------------
ty_array:
        mov     eax, ecx
        cmp     ecx, TY_ERROR
        jne     .go
        ret
.go:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     qword [rbp-16], 0
        mov     [rbp-16], edx
        mov     ecx, TY_ARRAY
        mov     edx, [rbp-8]
        mov     r8d, [rbp-16]
        call    ty_find
        test    eax, eax
        jnz     .out
        mov     ecx, [rbp-8]
        call    ty_size
        imul    rax, [rbp-16]
        cmp     rax, TY_MAX_BYTES
        jbe     .size_ok
        mov     eax, TY_MAX_BYTES+8
.size_ok:
        mov     [rbp-24], eax
        mov     ecx, TY_ARRAY
        mov     edx, [rbp-8]
        mov     r8d, [rbp-16]
        mov     r9d, [rbp-24]
        call    ty_add
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; ty_struct(ecx = struct id, edx = size) -> eax = struct type index
; ---------------------------------------------------------------------------
ty_struct:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     ecx, TY_STRUCT
        xor     edx, edx
        xor     r8d, r8d
        mov     r9d, [rbp-16]
        call    ty_add
        cmp     eax, TY_ERROR
        je      .out
        mov     [rbp-24], eax
        mov     rdx, rax
        shl     rdx, 5
        lea     rcx, [rel ty_tab]
        add     rcx, rdx
        mov     edx, [rbp-8]
        mov     [rcx+16], edx
        mov     eax, [rbp-24]
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; ty_named(ecx = name id) -> eax = TY_NAMED type index (deduped by name id)
;   The name id refers to the parser's name table; sema fixes these entries up
;   once every struct is known.
; ---------------------------------------------------------------------------
ty_named:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-24], rbx
        mov     [rbp-32], r12
        ; scan existing TY_NAMED entries
        mov     ebx, TY_PRIM_COUNT
        lea     r12, [rel ty_tab]
        mov     eax, TY_PRIM_COUNT
        shl     eax, 5
        add     r12, rax
.loop:
        mov     rax, [ty_count]
        cmp     rbx, rax
        jae     .add
        cmp     dword [r12], TY_NAMED
        jne     .next
        mov     eax, [r12+16]
        cmp     eax, [rbp-8]
        jne     .next
        mov     eax, ebx
        jmp     .out
.next:
        add     r12, 32
        inc     ebx
        jmp     .loop
.add:
        mov     ecx, TY_NAMED
        xor     edx, edx
        xor     r8d, r8d
        xor     r9d, r9d
        call    ty_add
        cmp     eax, TY_ERROR
        je      .out
        mov     [rbp-16], eax
        mov     rdx, rax
        shl     rdx, 5
        lea     rcx, [rel ty_tab]
        add     rcx, rdx
        mov     edx, [rbp-8]
        mov     [rcx+16], edx
        mov     eax, [rbp-16]
.out:
        mov     rbx, [rbp-24]
        mov     r12, [rbp-32]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_fixup_named(ecx = name id, edx = struct id, r8d = size, r9d = TY_STRUCT or TY_ENUM)
;   Turns every TY_NAMED entry for this name into a resolved one.
; ---------------------------------------------------------------------------
ty_fixup_named:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-32], rbx
        mov     [rbp-40], r12
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     [rbp-24], r8d
        mov     [rbp-28], r9d
        mov     ebx, TY_PRIM_COUNT
        lea     r12, [rel ty_tab]
        mov     eax, TY_PRIM_COUNT
        shl     eax, 5
        add     r12, rax
.loop:
        mov     rax, [ty_count]
        cmp     rbx, rax
        jae     .done
        cmp     dword [r12], TY_NAMED
        jne     .next
        mov     eax, [r12+16]
        cmp     eax, [rbp-8]
        jne     .next
        mov     eax, [rbp-28]
        mov     [r12], eax
        mov     eax, [rbp-16]
        mov     [r12+16], eax
        mov     eax, [rbp-24]
        mov     [r12+12], eax
.next:
        add     r12, 32
        inc     ebx
        jmp     .loop
.done:
        mov     rbx, [rbp-32]
        mov     r12, [rbp-40]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_recount_arrays() -- recompute array sizes after element types changed
; ---------------------------------------------------------------------------
ty_recount_arrays:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-32], rbx
        mov     [rbp-40], r12
        mov     ebx, TY_PRIM_COUNT
        lea     r12, [rel ty_tab]
        mov     eax, TY_PRIM_COUNT
        shl     eax, 5
        add     r12, rax
.loop:
        mov     rax, [ty_count]
        cmp     rbx, rax
        jae     .done
        cmp     dword [r12], TY_ARRAY
        jne     .next
        mov     ecx, [r12+4]
        call    ty_size
        test    eax, eax                ; -1: a struct with an error of its own
        jns     .sized
        mov     eax, 8                  ; already reported there
.sized:
        mov     ecx, [r12+8]
        imul    rax, rcx
        cmp     rax, TY_MAX_BYTES
        jbe     .size_ok
        mov     eax, TY_MAX_BYTES+8
.size_ok:
        mov     [r12+12], eax
.next:
        add     r12, 32
        inc     ebx
        jmp     .loop
.done:
        mov     rbx, [rbp-32]
        mov     r12, [rbp-40]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_too_big(ecx = type index) -> eax = 1 when the type, or anything it is an
;   array of or points to, is over TY_MAX_BYTES.
; ---------------------------------------------------------------------------
ty_too_big:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
.walk:
        mov     ecx, [rbp-8]
        call    ty_size
        cmp     eax, TY_MAX_BYTES
        jg      .yes
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .down
        cmp     eax, TY_PTR
        jne     .no
.down:
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     [rbp-8], eax
        jmp     .walk
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; ty_erase() -- behind the checker an enum is an Int. Types that are the same then
;   get one entry: ty_erased(ecx = type) -> eax. An element type is always made
;   before the type of its array or pointer.
; ---------------------------------------------------------------------------
ty_erase:
        push    rbx
        push    rsi
        push    rdi
        lea     rsi, [rel ty_tab]
        lea     rdi, [rel ty_map]
        xor     ebx, ebx
.type:
        cmp     rbx, [ty_count]
        jae     .done
        mov     [rdi+rbx*4], ebx
        mov     r8, rbx
        shl     r8, 5
        add     r8, rsi                 ; its entry
        mov     eax, [r8]
        cmp     eax, TY_ENUM
        jne     .composite
        mov     dword [rdi+rbx*4], TY_INT
        jmp     .next
.composite:
        cmp     eax, TY_ARRAY
        je      .elem
        cmp     eax, TY_PTR
        jne     .next
.elem:
        mov     edx, [r8+4]
        mov     edx, [rdi+rdx*4]
        mov     [r8+4], edx
        mov     r10d, [r8+8]
        lea     r9, [rsi+TY_PRIM_COUNT*32]
        mov     ecx, TY_PRIM_COUNT
.same:
        cmp     ecx, ebx
        jae     .next
        cmp     [r9], eax
        jne     .other
        cmp     [r9+4], edx
        jne     .other
        cmp     [r9+8], r10d
        jne     .other
        mov     [rdi+rbx*4], ecx
        jmp     .next
.other:
        add     r9, 32
        inc     ecx
        jmp     .same
.next:
        inc     ebx
        jmp     .type
.done:
        pop     rdi
        pop     rsi
        pop     rbx
        ret

ty_erased:
        mov     eax, ecx
        cmp     ecx, TY_CAP
        jae     .out
        lea     rdx, [rel ty_map]
        mov     eax, [rdx+rax*4]
.out:
        ret

; ---------------------------------------------------------------------------
; ty_total() -> eax = number of registered types
; ---------------------------------------------------------------------------
ty_total:
        mov     eax, [ty_count]
        ret
