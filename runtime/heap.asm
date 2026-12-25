; ============================================================================
;  The heap  --  runtime/heap.asm (docs/MEMORY_MODEL.md)
;  Included by runtime.asm. Objects (`new`) and the Strings a program makes.
;
;  * One range of addresses, in pages of 64 KiB. A page holds cells of one size, or a
;    large block takes whole pages. Memory is taken from Windows as it is needed.
;  * The shadow: one byte for each 16 bytes of the whole address space, at
;    astra_shadow + address/16. Above 0: may be used. Generated code looks there before it
;    goes through a pointer. What is not the heap reads as 1 (hp_fault makes it so when it
;    is first looked at), the addresses around null as 0.
;  * hp_collect frees what can no longer be reached. It takes every word on the stack, in
;    the global variables and in reached objects for a possible pointer, also into the
;    middle of a block. A deleted object is not used again as long as something points to
;    it: a stale pointer never reaches a new object, and is always found out.
;  Single-threaded.
; ============================================================================
%define HP_SPAN     (1 << 40)           ; addresses for the heap
%define HP_PAGES    (HP_SPAN >> 16)
%define HP_SMALL    32768               ; more is a large block
%define HP_GROW     16                  ; pages taken from Windows at a time, at least
%define HP_MIN      0x400000            ; bytes made between two collections, at least

; the state of a block, in the shadow of its first 16 bytes
%define HS_TEXT     1                   ; no pointers in it
%define HS_OBJECT   2
%define HS_INSIDE   4                   ; the rest of it
%define HS_MARK     0x40
%define HN_FULL     0x100               ; for hp_new: the caller writes all of a text
%define HS_DELETED  0xFF                ; the rest has 0
%define HS_DELMARK  0xFE

; what is known of a page
%define PG_KIND     0                   ; 0 free, 1 cells, 2 first and 3 further of a large block
%define PG_SIZE     4                   ; bytes of a cell; pages of the block; pages back to its first
%define PG_CELLS    8
%define PG_RECIP    12                  ; 2^32 / size, rounded up
%define PG_NEXT     16                  ; 1 + the next page of this size that has room
%define PG_STATE    20                  ; its memory: 0 zeroed, 1 used before, 2 given back
%define PG_CLASS    24
%define PG_LEN      32

extern VirtualAlloc
extern VirtualFree
extern __ImageBase

global astra_shadow
global astra_halloc
global astra_hvar
global astra_hfree
global astra_dead

section .rdata
align 2
hp_sizes:       dw 16, 32, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512
                dw 640, 768, 896, 1024, 1280, 1536, 1792, 2048, 2560, 3072, 3584, 4096
                dw 5456, 6544, 8192, 10912, 13104, 16384, 21840, 32768
hp_sizes_end:
%define HP_CLASSES ((hp_sizes_end - hp_sizes) / 2)
hp_env:         db "ASTRA_HEAP_MAX", 0
hp_env_every:   db "ASTRA_HEAP_EVERY", 0
rt_usedel:      db "astra: use after delete", 10, 0

section .bss
alignb 8
astra_shadow:   resq 1
hp_base:        resq 1
hp_pages:       resq 1                  ; the table of pages
hp_marks:       resq 1                  ; blocks still to look into; reached top at hp_mtop
hp_mroom:       resq 1                  ; end of its usable memory
hp_used:        resq 1                  ; pages 0 .. hp_used-1 have been in use
hp_ready:       resq 1                  ; pages 0 .. hp_ready-1 have memory
hp_first:       resq 1                  ; no page below is free
hp_taken:       resq 1                  ; pages in use
hp_max:         resq 1                  ; as many there may be
hp_since:       resq 1                  ; bytes given out since the last collection
hp_limit:       resq 1                  ; the next one comes after so many
hp_live:        resq 1                  ; bytes in use after the last one
hp_runs:        resq 1                  ; collections so far
hp_off:         resq 1                  ; 1: never collect
hp_every:       resq 1                  ; collect after so many bytes, 0: as it is worth it
hp_data:        resq 2*16               ; the sections with global variables: start, end
hp_data_end:    resq 1
hp_cur:         resq 64                 ; for each size: 1 + the page that is being filled
hp_cell:        resd 64                 ; its next cell
hp_avail:       resd 64                 ; 1 + a page that has room
hp_class:       resb HP_SMALL/16 + 8    ; number of 16-byte units -> size

section .text

; ---------------------------------------------------------------------------
; hp_init() -- at the start of the program
; ---------------------------------------------------------------------------
hp_init:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 64
        mov     rdx, 1 << 43
        call    .reserve
        mov     [astra_shadow], rax
        ; hp_fault fills the shadow of a mebibyte: nothing else may be in one with the heap
        mov     rdx, HP_SPAN + 0x100000
        call    .reserve
        add     rax, 0xFFFFF
        and     rax, -0x100000
        mov     [hp_base], rax
        mov     rdx, HP_PAGES * PG_LEN
        call    .reserve
        mov     [hp_pages], rax
        mov     rdx, HP_SPAN >> 1
        call    .reserve
        mov     [hp_marks], rax
        mov     [hp_mroom], rax
        ; null and the 64 KiB behind it, where Windows never has anything
        mov     rcx, [astra_shadow]
        mov     edx, 4096
        call    hp_commit
        mov     qword [hp_limit], HP_MIN
        ; units -> size
        lea     rsi, [hp_sizes]
        lea     rdi, [hp_class]
        xor     ebx, ebx                ; size
        xor     edx, edx                ; units
.class:
        movzx   eax, word [rsi+rbx*2]
        shr     eax, 4
.unit:
        mov     [rdi+rdx], bl
        inc     edx
        cmp     edx, eax
        jbe     .unit
        inc     ebx
        cmp     ebx, HP_CLASSES
        jb      .class
        ; the sections that global variables are in: those that can be written
        lea     rbx, [__ImageBase]
        mov     eax, [rbx+0x3C]
        add     rax, rbx                ; the PE header
        movzx   ecx, word [rax+6]       ; sections
        movzx   edx, word [rax+20]
        lea     rsi, [rax+rdx+24]
        lea     rdi, [hp_data]
.section:
        cmp     dword [rsi+36], 0       ; IMAGE_SCN_MEM_WRITE is the sign bit
        jge     .next
        mov     rax, '.rtbuf'           ; the buffers of the runtime
        cmp     [rsi], rax
        je      .next
        mov     eax, [rsi+12]
        add     rax, rbx
        mov     [rdi], rax
        mov     edx, [rsi+8]
        and     edx, -8
        add     rax, rdx
        mov     [rdi+8], rax
        add     rdi, 16
.next:
        add     rsi, 40
        dec     ecx
        jnz     .section
        mov     [hp_data_end], rdi
        ; ASTRA_HEAP_MAX: so many MiB
        mov     rax, HP_PAGES
        mov     [hp_max], rax
        lea     rcx, [hp_env]
        call    .number
        shl     rax, 4                  ; pages
        jz      .no_max
        cmp     rax, [hp_max]
        jae     .no_max
        mov     [hp_max], rax
.no_max:
        ; ASTRA_HEAP_EVERY: collect after so many bytes; 1 finds out in a test what
        ; hp_collect misses
        lea     rcx, [hp_env_every]
        call    .number
        test    rax, rax
        jz      .done
        mov     [hp_every], rax
        mov     [hp_limit], rax
.done:
        add     rsp, 64
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret
.number:                                ; rcx = name -> rax = the number in it, or 0
        sub     rsp, 40
        lea     rdx, [rbp-64]
        mov     r8d, 24
        call    GetEnvironmentVariableA
        add     rsp, 40
        lea     edx, [rax-1]
        cmp     edx, 11
        ja      .none
        lea     rsi, [rbp-64]
        xor     ecx, ecx
.digit:
        movzx   eax, byte [rsi]
        inc     rsi
        test    eax, eax
        jz      .end
        sub     eax, '0'
        cmp     eax, 9
        ja      .none
        imul    rcx, rcx, 10
        add     rcx, rax
        jmp     .digit
.end:
        mov     rax, rcx
        ret
.none:
        xor     eax, eax
        ret
.reserve:                               ; rdx = bytes -> rax
        sub     rsp, 40
        xor     ecx, ecx
        mov     r8d, 0x2000             ; MEM_RESERVE
        mov     r9d, 4                  ; PAGE_READWRITE
        call    VirtualAlloc
        test    rax, rax
        jz      rt_heap_oom
        add     rsp, 40
        ret

; hp_commit(rcx = address, rdx = bytes) -> rax = 0 when there is no memory
hp_commit:
        sub     rsp, 40
        mov     r8d, 0x1000             ; MEM_COMMIT
        mov     r9d, 4
        call    VirtualAlloc
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; hp_fault(rcx = address that could not be used) -> eax = 1 when it was in the shadow of
; something that is not the heap, and can be used now
; ---------------------------------------------------------------------------
hp_fault:
        push    rdi
        sub     rsp, 32
        mov     rax, rcx
        mov     rdx, [astra_shadow]
        test    rdx, rdx
        jz      .no
        sub     rax, rdx
        mov     rdx, 1 << 43
        cmp     rax, rdx
        jae     .no
        and     rcx, -65536
        mov     rdi, rcx
        mov     edx, 65536
        call    hp_commit
        test    rax, rax
        jz      .no
        cmp     rdi, [astra_shadow]     ; that of null stays 0
        jne     .fill
        add     rdi, 4096
        mov     ecx, 65536-4096
        jmp     .store
.fill:
        mov     ecx, 65536
.store:
        mov     al, 1
        rep stosb
        mov     eax, 1
        jmp     .out
.no:
        xor     eax, eax
.out:
        add     rsp, 32
        pop     rdi
        ret

; ---------------------------------------------------------------------------
; hp_take(ecx = pages) -> rax = the first of so many free pages side by side, now with
; memory, or -1. Their PG_STATE says whether it is zeroed.
; ---------------------------------------------------------------------------
hp_take:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        sub     rsp, 32
        mov     ebx, ecx
        mov     rax, [hp_taken]
        add     rax, rbx
        cmp     rax, [hp_max]
        ja      .none
        mov     rdi, [hp_pages]
        mov     rsi, [hp_first]
        mov     r12, [hp_used]
        xor     r13d, r13d              ; free ones so far
        xor     r14d, r14d              ; one of them has been given back
.look:
        cmp     rsi, r12
        jae     .end
        mov     rax, rsi
        shl     rax, 5
        cmp     dword [rdi+rax+PG_KIND], 0
        jne     .taken
        cmp     dword [rdi+rax+PG_STATE], 2
        jne     .kept
        mov     r14d, 1
.kept:
        inc     rsi
        inc     r13
        cmp     r13, rbx
        jb      .look
        sub     rsi, r13
        jmp     .found
.taken:
        xor     r13d, r13d
        xor     r14d, r14d
        inc     rsi
        jmp     .look
.end:                                   ; new ones, behind r13 free ones
        sub     rsi, r13
        lea     r12, [rsi+rbx]          ; hp_used from now on
        mov     rax, HP_PAGES
        cmp     r12, rax
        ja      .none
        mov     rcx, [hp_ready]
        cmp     r12, rcx
        jbe     .enough
        mov     r13, r12
        sub     r13, rcx
        mov     rax, rcx                ; an eighth more, so that it is not asked for often
        shr     rax, 3
        add     rax, HP_GROW
        cmp     r13, rax
        cmovb   r13, rax
        mov     rax, HP_PAGES
        sub     rax, rcx
        cmp     r13, rax
        cmova   r13, rax
        call    .grow
        test    eax, eax
        jnz     .enough
        mov     r13, r12                ; only what is needed
        sub     r13, [hp_ready]
        call    .grow
        test    eax, eax
        jz      .none
.enough:
        mov     [hp_used], r12
.found:
        test    r14d, r14d
        jz      .out
        mov     rcx, rsi                ; also for those that have memory: they keep it
        shl     rcx, 16
        add     rcx, [hp_base]
        mov     rdx, rbx
        shl     rdx, 16
        call    hp_commit
        test    rax, rax
        jz      .none
        mov     rax, rsi
        shl     rax, 5
        add     rax, rdi
        mov     ecx, ebx
.back:
        cmp     dword [rax+PG_STATE], 2
        jne     .was
        mov     dword [rax+PG_STATE], 0
.was:
        add     rax, PG_LEN
        dec     ecx
        jnz     .back
.out:
        add     [hp_taken], rbx
        cmp     rsi, [hp_first]
        jne     .kept_first
        lea     rax, [rsi+rbx]
        mov     [hp_first], rax
.kept_first:
        mov     rax, rsi
        jmp     .ret
.none:
        mov     rax, -1
.ret:
        add     rsp, 32
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret
.grow:                                  ; r13 more pages with memory, table and shadow
        sub     rsp, 40
        mov     rcx, [hp_ready]
        shl     rcx, 16
        add     rcx, [hp_base]
        mov     rdx, r13
        shl     rdx, 16
        call    hp_commit
        test    rax, rax
        jz      .no_room
        mov     rcx, [hp_ready]
        shl     rcx, 5
        add     rcx, [hp_pages]
        mov     rdx, r13
        shl     rdx, 5
        call    hp_commit
        test    rax, rax
        jz      .no_room
        mov     rcx, [hp_ready]
        shl     rcx, 16
        add     rcx, [hp_base]
        shr     rcx, 4
        add     rcx, [astra_shadow]
        mov     rdx, r13
        shl     rdx, 12
        call    hp_commit
        test    rax, rax
        jz      .no_room
        add     [hp_ready], r13
        mov     eax, 1
        add     rsp, 40
        ret
.no_room:
        xor     eax, eax
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; hp_new(rcx = bytes, edx = HS_TEXT or HS_OBJECT) -> rax = 16-byte aligned, zeroed unless
; edx has HN_FULL.
; Never null: without memory the program ends with "astra: out of memory".
; ---------------------------------------------------------------------------
hp_new:
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 56
        mov     esi, edx                ; esi = state
        cmp     rcx, HP_SMALL
        ja      .large
        lea     eax, [rcx+15]
        shr     eax, 4
        lea     rdx, [hp_class]
        movzx   ebx, byte [rdx+rax]     ; ebx = size
        lea     rdx, [hp_sizes]
        movzx   edi, word [rdx+rbx*2]   ; edi = its bytes
        add     [hp_since], rdi
        mov     rax, [hp_since]
        cmp     rax, [hp_limit]
        jae     .collect
.page:
        lea     rdx, [hp_cur]
        mov     rax, [rdx+rbx*8]
        test    rax, rax
        jz      .next_page
        dec     rax
        mov     r8, rax
        shl     r8, 5
        add     r8, [hp_pages]          ; r8 = the page
        lea     rdx, [hp_cell]
        mov     ecx, [rdx+rbx*4]        ; ecx = cell
        shl     rax, 16
        add     rax, [hp_base]          ; rax = its memory
        mov     r9d, ecx
        imul    r9d, edi
        add     rax, r9                 ; rax = the cell
        mov     r9, rax
        shr     r9, 4
        add     r9, [astra_shadow]      ; r9 = its shadow
        mov     r10d, edi
        shr     r10d, 4                 ; units
.cell:
        cmp     ecx, [r8+PG_CELLS]
        jae     .next_page
        inc     ecx
        cmp     byte [r9], 0
        je      .found
        add     rax, rdi
        add     r9, r10
        jmp     .cell
.found:
        mov     [rdx+rbx*4], ecx
        mov     [r9], sil
        cmp     esi, HS_OBJECT          ; no pointer goes into a text
        jne     .marked
        cmp     r10d, 64
        ja      .inside_long
.inside:
        dec     r10d
        jz      .marked
        inc     r9
        mov     byte [r9], HS_INSIDE
        jmp     .inside
.marked:
        cmp     dword [r8+PG_STATE], 0
        je      .out
        test    esi, HN_FULL
        jnz     .out
        mov     rdx, rax                ; it was in use before
        pxor    xmm0, xmm0
        cmp     edi, 512
        ja      .zero_long
.zero:
        movdqa  [rdx], xmm0
        add     rdx, 16
        sub     edi, 16
        jnz     .zero
.out:
        add     rsp, 56
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        ret
.inside_long:
        mov     rdx, rax
        mov     r11d, edi
        lea     rdi, [r9+1]
        lea     ecx, [r10-1]
        mov     al, HS_INSIDE
        rep stosb
        mov     rax, rdx
        mov     edi, r11d
        jmp     .marked
.zero_long:
        mov     ecx, edi
        shr     ecx, 3
        mov     rdi, rdx
        xor     eax, eax
        rep stosq
        mov     rax, rdx
        jmp     .out
.next_page:
        lea     rdx, [hp_avail]
        mov     eax, [rdx+rbx*4]
        test    eax, eax
        jz      .new_page
        mov     r8d, eax
        dec     r8
        shl     r8, 5
        add     r8, [hp_pages]
        mov     ecx, [r8+PG_NEXT]
        mov     [rdx+rbx*4], ecx
        jmp     .use_page
.new_page:
        mov     ecx, 1
        call    hp_take
        cmp     rax, -1
        je      .no_page
        mov     r8, rax
        shl     r8, 5
        add     r8, [hp_pages]
        inc     rax
        mov     r10, rax
        mov     dword [r8+PG_KIND], 1
        mov     [r8+PG_SIZE], edi
        mov     [r8+PG_CLASS], ebx
        mov     eax, 65536
        xor     edx, edx
        div     edi
        mov     [r8+PG_CELLS], eax
        mov     rax, 1 << 32
        xor     edx, edx
        mov     ecx, edi
        div     rcx
        inc     eax
        mov     [r8+PG_RECIP], eax
        mov     rax, r10
.use_page:
        lea     rdx, [hp_cur]
        mov     [rdx+rbx*8], rax
        lea     rdx, [hp_cell]
        mov     dword [rdx+rbx*4], 0
        jmp     .page
.no_page:                               ; the last chance is what can be freed
        cmp     qword [hp_since], 0
        je      rt_heap_oom
        call    hp_collect
        cmp     qword [hp_off], 0
        jne     rt_heap_oom
        jmp     .page
.collect:
        call    hp_collect
        add     [hp_since], rdi
        jmp     .page

.large:
        mov     rax, HP_SPAN
        cmp     rcx, rax
        ja      rt_heap_oom             ; also a negative number
        mov     [rsp+32], rcx
        lea     rbx, [rcx+65535]
        shr     rbx, 16                 ; pages
        mov     rdi, rbx
        shl     rdi, 16
        add     [hp_since], rdi
        mov     rax, [hp_since]
        cmp     rax, [hp_limit]
        jb      .take
        call    hp_collect
        add     [hp_since], rdi
.take:
        mov     ecx, ebx
        call    hp_take
        cmp     rax, -1
        jne     .got
        call    hp_collect
        cmp     qword [hp_off], 0
        jne     rt_heap_oom
        mov     ecx, ebx
        call    hp_take
        cmp     rax, -1
        je      rt_heap_oom
        add     [hp_since], rdi
.got:
        mov     r12, rax
        shl     r12, 16
        add     r12, [hp_base]          ; r12 = the block
        shl     rax, 5
        add     rax, [hp_pages]
        mov     r8, rax
        mov     dword [r8+PG_KIND], 2
        mov     [r8+PG_SIZE], ebx
        xor     edx, edx
        mov     r9, r12
.each:
        cmp     dword [r8+PG_STATE], 0
        je      .zeroed
        test    esi, HN_FULL
        jnz     .zeroed
        mov     rdi, r9
        mov     ecx, 8192
        xor     eax, eax
        rep stosq
.zeroed:
        test    edx, edx
        jz      .first_page
        mov     dword [r8+PG_KIND], 3
        mov     [r8+PG_SIZE], edx
.first_page:
        mov     dword [r8+PG_STATE], 1
        add     r8, PG_LEN
        add     r9, 65536
        inc     edx
        cmp     edx, ebx
        jb      .each
        mov     rdi, r12
        shr     rdi, 4
        add     rdi, [astra_shadow]
        mov     rdx, rdi
        cmp     esi, HS_OBJECT
        jne     .large_marked
        mov     rcx, [rsp+32]
        add     rcx, 15
        shr     rcx, 4
        mov     al, HS_INSIDE
        rep stosb
.large_marked:
        mov     [rdx], sil
        mov     rax, r12
        jmp     .out

; ---------------------------------------------------------------------------
; astra_halloc(rcx = bytes) -> rax = a new object, all zero
; ---------------------------------------------------------------------------
astra_halloc:
        mov     edx, HS_OBJECT
        jmp     hp_new

; ---------------------------------------------------------------------------
; astra_hvar(rcx = bytes) -> rax = zeroed memory for a variable whose address outlives its
; block. It is not the start of the object, so `delete &x` is still an invalid delete.
; ---------------------------------------------------------------------------
astra_hvar:
        sub     rsp, 40
        add     rcx, 16
        call    astra_halloc
        add     rax, 16
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; hp_block(rax = address - hp_base, below the used part) -> rax = the shadow of the block
; it is in, r8 = its page, r9 = its bytes / 16; rax = 0: in no block. Keeps rcx.
; ---------------------------------------------------------------------------
%macro HP_BLOCK 0                       ; jumps to .in_none
        mov     r8, rax
        shr     r8, 16
        shl     r8, 5
        add     r8, [hp_pages]
        mov     edx, [r8+PG_KIND]
        cmp     edx, 1
        jne     %%large
        movzx   edx, ax
        and     rax, -65536
        mov     r10d, [r8+PG_RECIP]
        imul    r10, rdx
        shr     r10, 32                 ; its cell
        cmp     r10d, [r8+PG_CELLS]
        jae     .in_none
        mov     r9d, [r8+PG_SIZE]
        imul    r10d, r9d
        add     rax, r10
        shr     r9d, 4
        jmp     %%have
%%large:
        test    edx, edx
        jz      .in_none
        cmp     edx, 2
        je      %%first
        mov     edx, [r8+PG_SIZE]
        mov     r9d, edx
        shl     r9, 5
        sub     r8, r9
        shl     rdx, 16
        sub     rax, rdx
%%first:
        and     rax, -65536
        mov     r9d, [r8+PG_SIZE]
        shl     r9, 12
%%have:
        add     rax, [hp_base]
        shr     rax, 4
        add     rax, [astra_shadow]
%endmacro

; ---------------------------------------------------------------------------
; astra_hfree(rcx = pointer) -- `delete`. Null does nothing. "astra: double delete" for an
; object that has been deleted, "astra: invalid delete" for what is not the start of one.
; ---------------------------------------------------------------------------
astra_hfree:
        test    rcx, rcx
        jz      .done
        mov     rax, rcx
        sub     rax, [hp_base]
        mov     rdx, [hp_used]
        shl     rdx, 16
        cmp     rax, rdx
        jae     .in_none
        HP_BLOCK
        mov     rdx, rcx
        test    dl, 15
        jnz     .in_none
        shr     rdx, 4
        add     rdx, [astra_shadow]
        cmp     rax, rdx
        jne     .in_none
        mov     dl, [rax]
        cmp     dl, HS_DELETED
        je      .double
        cmp     dl, HS_OBJECT
        jne     .in_none
        mov     byte [rax], HS_DELETED
        cmp     r9, 64
        ja      .long
.clear:
        dec     r9d
        jz      .done
        inc     rax
        mov     byte [rax], 0
        jmp     .clear
.long:
        push    rdi
        lea     rdi, [rax+1]
        lea     rcx, [r9-1]
        xor     eax, eax
        rep stosb
        pop     rdi
.done:
        ret
.in_none:
        sub     rsp, 40
        lea     rsi, [rel rt_ifree]
        jmp     rt_die
.double:
        sub     rsp, 40
        lea     rsi, [rel rt_dfree]
        jmp     rt_die

; ---------------------------------------------------------------------------
; hp_collect() -- free everything that cannot be reached. Keeps the registers that
; functions keep.
; ---------------------------------------------------------------------------
hp_collect:
        cmp     qword [hp_off], 0
        je      .on
        mov     rax, 0x7FFFFFFFFFFFFFFF
        mov     [hp_limit], rax
        ret
.on:
        push    rbp                     ; on the stack, where they are looked at
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 56
        inc     qword [hp_runs]
        mov     r12, [hp_marks]         ; r12 = end of the blocks to look into
        mov     r13, [hp_base]
        mov     r14, [hp_used]
        shl     r14, 16                 ; r14 = bytes of the heap
        mov     rcx, rsp
        mov     rdx, [gs:8]             ; where the stack begins
        mov     r15, rdx
        sub     r15, rcx                ; r15 = bytes of all this
        call    .words
        lea     rbx, [hp_data]
.section:
        cmp     rbx, [hp_data_end]
        jae     .reached
        mov     rcx, [rbx]
        mov     rdx, [rbx+8]
        mov     rax, rdx
        sub     rax, rcx
        add     r15, rax
        call    .words
        add     rbx, 16
        jmp     .section
.reached:                               ; the pointers in what has been reached
        cmp     r12, [hp_marks]
        je      .sweep
        sub     r12, 16
        mov     rcx, [r12]
        mov     rdx, [r12+8]
        call    .words
        jmp     .reached

; every word from rcx to rdx
.words:
        push    rsi
        push    rdi
        sub     rsp, 40
        mov     rsi, rcx
        mov     rdi, rdx
.word:
        cmp     rsi, rdi
        jae     .words_end
        mov     rax, [rsi]
        add     rsi, 8
        sub     rax, r13
        cmp     rax, r14
        jae     .word
        HP_BLOCK
        mov     dl, [rax]
        cmp     dl, HS_OBJECT
        je      .object
        cmp     dl, HS_TEXT
        je      .text
        cmp     dl, HS_DELETED
        jne     .word
        mov     byte [rax], HS_DELMARK
        jmp     .word
.in_none:
        jmp     .word
.text:
        mov     byte [rax], HS_TEXT | HS_MARK
        jmp     .word
.object:
        mov     byte [rax], HS_OBJECT | HS_MARK
        cmp     r12, [hp_mroom]
        jb      .push
        mov     [rsp+32], rax
        mov     [rsp+24], r9
        mov     rcx, r12
        mov     edx, 0x100000
        call    hp_commit
        test    rax, rax
        jz      rt_heap_oom
        add     qword [hp_mroom], 0x100000
        mov     rax, [rsp+32]
        mov     r9, [rsp+24]
.push:
        sub     rax, [astra_shadow]
        shl     rax, 4
        mov     [r12], rax
        shl     r9, 4
        add     rax, r9
        mov     [r12+8], rax
        add     r12, 16
        jmp     .word
.words_end:
        add     rsp, 40
        pop     rdi
        pop     rsi
        ret

; what has no mark is free
.sweep:
        lea     rdi, [hp_cur]
        mov     ecx, 64
        xor     eax, eax
        rep stosq
        lea     rdi, [hp_avail]
        mov     ecx, 32
        rep stosq
        xor     r12d, r12d              ; bytes in use
        mov     rbx, [hp_used]          ; from the last page, so that the lists go up
.page:
        test    rbx, rbx
        jz      .swept
        dec     rbx
        mov     rsi, rbx
        shl     rsi, 5
        add     rsi, [hp_pages]         ; rsi = page
        mov     rdi, rbx
        shl     rdi, 16
        add     rdi, r13
        shr     rdi, 4
        add     rdi, [astra_shadow]     ; rdi = its shadow
        mov     eax, [rsi+PG_KIND]
        cmp     eax, 1
        je      .cells
        cmp     eax, 2
        jne     .page
        mov     al, [rdi]
        mov     ecx, [rsi+PG_SIZE]
        cmp     al, HS_DELMARK
        je      .large_deleted
        test    al, al
        js      .large_free
        test    al, HS_MARK
        jz      .large_free
        and     al, ~HS_MARK
        jmp     .large_kept
.large_deleted:
        mov     al, HS_DELETED
.large_kept:
        mov     [rdi], al
        shl     rcx, 16
        add     r12, rcx
        jmp     .page
.large_free:
        mov     r9d, ecx
        shl     rcx, 12
        xor     eax, eax
        rep stosb
        sub     [hp_taken], r9
        mov     edx, 1
        cmp     r9d, 16                 ; a mebibyte goes back to Windows
        jb      .state
        mov     [rsp+32], r9
        mov     rcx, rbx
        shl     rcx, 16
        add     rcx, r13
        mov     rdx, r9
        shl     rdx, 16
        mov     r8d, 0x4000             ; MEM_DECOMMIT
        call    VirtualFree
        mov     r9, [rsp+32]
        mov     edx, 2
        test    eax, eax
        jnz     .state
        mov     edx, 1
.state:
        mov     dword [rsi+PG_KIND], 0
        mov     [rsi+PG_STATE], edx
        add     rsi, PG_LEN
        dec     r9d
        jnz     .state
        jmp     .freed_page
.cells:
        mov     r8d, [rsi+PG_CELLS]
        mov     r9d, [rsi+PG_SIZE]
        shr     r9d, 4                  ; units
        xor     r10d, r10d              ; cells in use
        xor     r11d, r11d              ; cells that are free now and were not
.cell:
        mov     al, [rdi]
        test    al, al
        jz      .cell_next
        js      .cell_deleted
        test    al, HS_MARK
        jz      .cell_free
        and     byte [rdi], ~HS_MARK
        inc     r10d
        jmp     .cell_next
.cell_deleted:
        cmp     al, HS_DELMARK
        jne     .cell_free
        mov     byte [rdi], HS_DELETED
        inc     r10d
        jmp     .cell_next
.cell_free:
        inc     r11d
        mov     rdx, rdi
        mov     ecx, r9d
.cell_clear:
        mov     byte [rdx], 0
        inc     rdx
        dec     ecx
        jnz     .cell_clear
.cell_next:
        add     rdi, r9
        dec     r8d
        jnz     .cell
        test    r11d, r11d
        jz      .same_state
        mov     dword [rsi+PG_STATE], 1
.same_state:
        mov     eax, r10d
        mov     ecx, [rsi+PG_SIZE]
        imul    rax, rcx
        add     r12, rax
        test    r10d, r10d
        jz      .page_free
        cmp     r10d, [rsi+PG_CELLS]
        je      .page
        mov     eax, [rsi+PG_CLASS]
        lea     rdx, [hp_avail]
        mov     ecx, [rdx+rax*4]
        mov     [rsi+PG_NEXT], ecx
        lea     ecx, [rbx+1]
        mov     [rdx+rax*4], ecx
        jmp     .page
.page_free:
        mov     dword [rsi+PG_KIND], 0
        dec     qword [hp_taken]
.freed_page:
        cmp     rbx, [hp_first]
        jae     .page
        mov     [hp_first], rbx
        jmp     .page
.swept:
        mov     [hp_live], r12
        mov     qword [hp_since], 0
        add     r12, r15                ; the more there is to look at, the later the next
        mov     eax, HP_MIN
        cmp     r12, rax
        cmovb   r12, rax
        mov     rax, [hp_every]
        test    rax, rax
        cmovnz  r12, rax
        mov     [hp_limit], r12
        add     rsp, 56
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; astra_dead(rcx = address in the shadow) -- what is there is not above 0. Never returns.
; ---------------------------------------------------------------------------
astra_dead:
        sub     rcx, [astra_shadow]
        cmp     rcx, 65536 / 16
        jb      astra_null_deref
        sub     rsp, 40
        lea     rsi, [rel rt_usedel]
        jmp     rt_die
