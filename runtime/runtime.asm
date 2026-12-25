; ============================================================================
;  Astra Runtime  --  runtime/runtime.asm
;  Target: x86-64 Windows (PE/COFF), NASM syntax.
;
;  Freestanding: no CRT, no CRT initialisers, no hidden allocations.
;  Everything talks to kernel32 directly.  Float formatting is implemented
;  here in NASM (6 fractional digits, trailing zeros trimmed; large/small
;  magnitudes switch to scientific notation).  Shortest round-trip printing
;  is a documented, planned improvement -- it is NOT claimed to work yet.
;
;  ABI used by generated code (Microsoft x64):
;      Int    -> rcx
;      Float  -> xmm0
;      Bool   -> rcx (0 / 1)
;      Char   -> rcx (code point, ASCII range in stage 1)
;      String -> rcx = pointer to UTF-8 bytes, rdx = byte length
; ============================================================================

default rel
bits 64

%include "unicode.asm"

global astra_entry
global astra_print_str
global astra_print_int
global astra_print_bool
global astra_print_char
global astra_print_float
global astra_print_nl
global astra_flush
global astra_alloc
global astra_free
global astra_rt_init
global astra_str_eq
global astra_panic
global astra_set_target
global astra_div_zero
global astra_shift_range
global astra_bounds_fail
global astra_halloc
global astra_hfree
global astra_null_deref
global astra_chkstk

%define HS_NSB      24                  ; string builders: 0..15 programs, 16..23 std and runtime
%define HS_FMT      23                  ; the one print_float writes into for __fmt_float
%define HS_NFILE    64                  ; open files; a power of two
%define HS_NPROC    256                 ; programs that go on; a power of two
%define HS_INBUF    4096
%define HS_MAXARG   256
%define HS_NARENA   8                   ; a power of two
%define HS_NCATCH   4
%define HS_ARENA_BLOCK 0x100000
%define HEAP_CAP      0x40000000          ; live bytes: 1 GiB
%define HEAP_DEAD_MAX 32768               ; freed addresses kept over a rehash

extern GetStdHandle
extern WriteFile
extern ExitProcess
extern GetProcessHeap
extern HeapAlloc
extern HeapFree
extern AddVectoredExceptionHandler
extern SetThreadStackGuarantee

extern astra_main

section .rdata
rt_nl:        db 10
rt_dot:       db "."
rt_zero:      db "0.0"
rt_zero_dot:  db ".0"
rt_true:      db "true"
rt_false:     db "false"
rt_nan:       db "nan"
rt_inf:       db "inf"
rt_plus:      db "+"
rt_minus:     db "-"
rt_e:         db "e"
rt_panic:     db "astra: runtime panic", 10
rt_divzero:   db "astra: division by zero", 10, 0
rt_shiftrange: db "astra: shift count out of range", 10, 0
rt_bounds:    db "astra: index out of bounds", 10, 0
hs_nul:       db "NUL", 0
rt_oom:       db "astra: out of memory", 10, 0
rt_dfree:     db "astra: double delete", 10, 0
rt_ifree:     db "astra: invalid delete", 10, 0
rt_nullptr:   db "astra: null pointer dereference", 10, 0
rt_stackovf:  db "astra: stack overflow", 10
RT_STACKOVF_LEN equ $ - rt_stackovf

align 8
c_ten:        dq 10.0
c_one:        dq 1.0
c_1e15:       dq 1.0e15
c_1e_minus4:  dq 1.0e-4
c_round6:     dq 0.0000005

section .bss
rt_stderr:    resq 1
rt_target:    resq 1                    ; 1 = stdout, 2 = stderr
rt_itoa_buf:  resb 32
rt_guarantee: resd 1
; Heap table: open addressing, linear probing, 16-byte slots
;   +0 address (0 = empty)   +8 size in bytes, or -1 once deleted
rt_htab:      resq 1
rt_hcap:      resq 1                    ; slots, a power of two
rt_hused:     resq 1                    ; non-empty slots (live + deleted)
rt_hlive:     resq 1                    ; live blocks
rt_hbytes:    resq 1                    ; live bytes, at most HEAP_CAP

section .text

; ---------------------------------------------------------------------------
; astra_rt_init -- cache the stderr handle, for the overflow handler.
; ---------------------------------------------------------------------------
astra_rt_init:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     rcx, -12                  ; STD_ERROR_HANDLE
        call    GetStdHandle
        mov     [rt_stderr], rax
        mov     qword [rt_target], 1
        leave
        ret

; ---------------------------------------------------------------------------
; astra_entry -- PE entry point.  Calls astra_main, exits with its code.
; ---------------------------------------------------------------------------
astra_entry:
        cld                               ; DF must be clear for every rep movs/stos
        mov     rbp, rsp
        and     rsp, -16
        sub     rsp, 32
        call    astra_rt_init
        lea     rcx, [rel rt_guarantee]   ; reserve stack for the overflow handler
        mov     dword [rcx], 32768
        call    SetThreadStackGuarantee
        mov     ecx, 1                    ; first handler
        lea     rdx, [rel astra_veh]
        call    AddVectoredExceptionHandler
        call    astra_main
        mov     ecx, eax
        call    ExitProcess

; ---------------------------------------------------------------------------
; astra_veh(rcx = EXCEPTION_POINTERS*) -- vectored exception handler.
; EXCEPTION_STACK_OVERFLOW: message on stderr, exit 101, using almost no
; stack (two direct kernel32 calls).  Anything else: continue the search, so
; access violations behave exactly as before.
; ---------------------------------------------------------------------------
astra_veh:
        mov     rax, [rcx]                ; EXCEPTION_RECORD*
        cmp     dword [rax], 0xC00000FD
        jne     .other
        sub     rsp, 56
        mov     rcx, [rel rt_stderr]
        lea     rdx, [rel rt_stackovf]
        mov     r8d, RT_STACKOVF_LEN
        lea     r9, [rsp+40]
        mov     qword [rsp+32], 0
        call    WriteFile
        mov     ecx, 101
        call    ExitProcess
.other:
        cmp     qword [hs_catch], 0       ; a wrong address while __catch waits is an
        je      .search                   ; error like the others
        cmp     dword [rax], 0xC0000005
        jne     .search
        mov     rdx, [rcx+8]              ; CONTEXT*
        lea     rax, [rel .landing]
        mov     [rdx+0xF8], rax           ; Rip
        mov     eax, -1                   ; EXCEPTION_CONTINUE_EXECUTION
        ret
.landing:
        mov     ecx, 101
        jmp     hs_leave
.search:
        xor     eax, eax                  ; EXCEPTION_CONTINUE_SEARCH
        ret

; ---------------------------------------------------------------------------
; astra_chkstk(eax = frame bytes) -- probe every 4 KiB page below rsp, in
; order, so the guard page is hit one page at a time.  Clobbers only rax,
; r11 and flags; rsp is unchanged.
; ---------------------------------------------------------------------------
astra_chkstk:
        mov     eax, eax
        mov     r11, rsp
.page:
        cmp     rax, 4096
        jbe     .last
        sub     r11, 4096
        test    [r11], eax
        sub     rax, 4096
        jmp     .page
.last:
        sub     r11, rax
        test    [r11], eax
        ret

; ---------------------------------------------------------------------------
; astra_print_str(rcx = ptr, rdx = len)
; ---------------------------------------------------------------------------
astra_print_str:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        test    rdx, rdx
        jz      .done
        cmp     qword [rt_target], 2
        ja      .to_builder
        cmp     qword [hs_capture], 0
        jne     .captured
        mov     ecx, [rt_target]
        dec     ecx
        mov     rdx, [rbp-8]
        mov     r8,  [rbp-16]
        call    uc_write
.done:
        leave
        ret
.to_builder:                              ; __fmt_float
        mov     r8, rdx
        mov     rdx, rcx
        mov     ecx, HS_FMT
        call    hs_append
        leave
        ret
.captured:                                ; __capture
        mov     r8, rdx
        mov     rdx, rcx
        mov     rcx, [hs_capture]
        dec     rcx
        call    hs_append
        leave
        ret

; ---------------------------------------------------------------------------
; astra_print_int(rcx = signed 64-bit)
; ---------------------------------------------------------------------------
astra_print_int:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rdi
        mov     rax, rcx
        xor     r8d, r8d
        test    rax, rax
        jns     .positive
        mov     r8d, 1
        mov     r9, 0
        sub     r9, rax
        mov     rax, r9
.positive:
        lea     rdi, [rel rt_itoa_buf+31]
        mov     rcx, 10
.digits:
        xor     edx, edx
        div     rcx
        add     dl, '0'
        dec     rdi
        mov     [rdi], dl
        test    rax, rax
        jnz     .digits
        test    r8d, r8d
        jz      .emit
        dec     rdi
        mov     byte [rdi], '-'
.emit:
        lea     rdx, [rel rt_itoa_buf+31]
        sub     rdx, rdi
        mov     rcx, rdi
        call    astra_print_str
        mov     rdi, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; astra_print_bool(rcx = 0/1)
; ---------------------------------------------------------------------------
astra_print_bool:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        test    rcx, rcx
        jz      .false
        lea     rcx, [rel rt_true]
        mov     rdx, 4
        call    astra_print_str
        leave
        ret
.false:
        lea     rcx, [rel rt_false]
        mov     rdx, 5
        call    astra_print_str
        leave
        ret

; ---------------------------------------------------------------------------
; astra_print_char(rcx = byte)
; ---------------------------------------------------------------------------
astra_print_char:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], cl
        lea     rcx, [rbp-8]
        mov     rdx, 1
        call    astra_print_str
        leave
        ret

; ---------------------------------------------------------------------------
; astra_print_nl()
; ---------------------------------------------------------------------------
astra_print_nl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        lea     rcx, [rel rt_nl]
        mov     rdx, 1
        call    astra_print_str
        leave
        ret

; ---------------------------------------------------------------------------
; astra_print_float(xmm0 = double)
;
;   |x| in [1e-4, 1e15) -> fixed notation, 6 fractional digits, zeros trimmed
;   otherwise           -> <mantissa>e<+/-exp>
; ---------------------------------------------------------------------------
astra_print_float:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 192
        mov     [rbp-8],  rbx
        mov     [rbp-16], rsi
        mov     [rbp-24], rdi

        movq    rax, xmm0
        mov     rcx, rax
        shr     rcx, 52
        and     ecx, 0x7ff
        cmp     ecx, 0x7ff
        je      .special

        mov     rdx, rax
        shl     rdx, 1                    ; drop the sign bit
        test    rdx, rdx
        jz      .zero

        test    rax, rax
        jns     .positive
        mov     [rbp-64], rax             ; WriteFile may clobber xmm0
        lea     rcx, [rel rt_minus]
        mov     rdx, 1
        call    astra_print_str
        mov     rax, [rbp-64]
        btc     rax, 63
        movq    xmm0, rax
.positive:
        movsd   xmm1, [rel c_1e15]
        comisd  xmm0, xmm1
        jae     .sci
        movsd   xmm1, [rel c_1e_minus4]
        comisd  xmm0, xmm1
        jb      .sci
        call    .fixed
        jmp     .done
.zero:
        test    rax, rax                  ; negative zero keeps its sign
        jns     .zero_pos
        lea     rcx, [rel rt_minus]
        mov     rdx, 1
        call    astra_print_str
.zero_pos:
        lea     rcx, [rel rt_zero]
        mov     rdx, 3
        call    astra_print_str
        jmp     .done
.special:
        mov     [rbp-64], rax
        mov     rdx, rax
        shl     rdx, 12                  ; mantissa bits only
        test    rdx, rdx
        jz      .sp_inf_check
        lea     rcx, [rel rt_nan]
        mov     rdx, 3
        call    astra_print_str
        jmp     .done
.sp_inf_check:
        mov     rax, [rbp-64]
        test    rax, rax
        jns     .sp_inf
        lea     rcx, [rel rt_minus]
        mov     rdx, 1
        call    astra_print_str
.sp_inf:
        lea     rcx, [rel rt_inf]
        mov     rdx, 3
        call    astra_print_str
        jmp     .done
.sci:
        xor     ebx, ebx
.sci_hi:
        comisd  xmm0, [rel c_ten]
        jb      .sci_hi_done
        divsd   xmm0, [rel c_ten]
        inc     ebx
        jmp     .sci_hi
.sci_hi_done:
        comisd  xmm0, [rel c_one]
        jae     .sci_norm_done
        mulsd   xmm0, [rel c_ten]
        dec     ebx
        jmp     .sci_hi_done
.sci_norm_done:
        ; a mantissa that rounds up to 10.0 becomes 1.0 with the next exponent
        movsd   xmm1, xmm0
        addsd   xmm1, [rel c_round6]
        comisd  xmm1, [rel c_ten]
        jb      .sci_keep
        divsd   xmm0, [rel c_ten]
        inc     ebx
.sci_keep:
        mov     [rbp-72], ebx             ; .fixed uses rbx; keep the exponent here
        call    .fixed
        lea     rcx, [rel rt_e]
        mov     rdx, 1
        call    astra_print_str
        mov     ebx, [rbp-72]
        test    ebx, ebx
        js      .sci_neg
        lea     rcx, [rel rt_plus]
        mov     rdx, 1
        call    astra_print_str
        mov     ebx, [rbp-72]
        jmp     .sci_exp
.sci_neg:
        lea     rcx, [rel rt_minus]
        mov     rdx, 1
        call    astra_print_str
        mov     ebx, [rbp-72]
        neg     ebx
.sci_exp:
        movsxd  rcx, ebx
        call    astra_print_int
        jmp     .done
; ---- internal: print xmm0 (non-negative) in fixed notation ---------------
.fixed:
        sub     rsp, 8                    ; call pushed 8: keep rsp 16-aligned for calls
        addsd   xmm0, [rel c_round6]
        cvttsd2si rax, xmm0
        mov     [rbp-32], rax
        cvtsi2sd xmm1, rax
        subsd   xmm0, xmm1
        movsd   [rbp-40], xmm0
        mov     rcx, [rbp-32]
        call    astra_print_int
        lea     rdi, [rbp-128]
        mov     ebx, 6
        movsd   xmm0, [rbp-40]
.fixed_loop:
        mulsd   xmm0, [rel c_ten]
        cvttsd2si rax, xmm0
        cvtsi2sd xmm1, rax
        subsd   xmm0, xmm1
        movsd   [rbp-40], xmm0
        add     al, '0'
        mov     [rdi], al
        inc     rdi
        dec     ebx
        jnz     .fixed_loop
        lea     rsi, [rbp-128]
        lea     rbx, [rbp-122]
.fixed_trim:
        cmp     rbx, rsi
        jbe     .fixed_emit
        cmp     byte [rbx-1], '0'
        jne     .fixed_emit
        dec     rbx
        jmp     .fixed_trim
.fixed_emit:
        mov     rdx, rbx
        sub     rdx, rsi
        test    rdx, rdx
        jz      .fixed_dotzero
        lea     rcx, [rel rt_dot]
        mov     [rbp-48], rsi
        mov     [rbp-56], rdx
        mov     rdx, 1
        call    astra_print_str
        mov     rsi, [rbp-48]
        mov     rdx, [rbp-56]
        mov     rcx, rsi
        call    astra_print_str
        add     rsp, 8
        ret
.fixed_dotzero:
        lea     rcx, [rel rt_zero_dot]
        mov     rdx, 2
        call    astra_print_str
.fixed_ret:
        add     rsp, 8
        ret

.done:
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        mov     rdi, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; astra_flush() -- stdout is unbuffered.
; ---------------------------------------------------------------------------
astra_flush:
        ret

; ---------------------------------------------------------------------------
; astra_str_eq(rcx = a, rdx = alen, r8 = b, r9 = blen) -> rax = 1/0
; ---------------------------------------------------------------------------
astra_str_eq:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rsi
        cmp     rdx, r9
        jne     .no
        test    rdx, rdx
        jz      .yes
        mov     rsi, rdx
.loop:
        mov     al, [rcx]
        cmp     al, [r8]
        jne     .no
        inc     rcx
        inc     r8
        dec     rsi
        jnz     .loop
.yes:
        mov     eax, 1
        mov     rsi, [rbp-8]
        leave
        ret
.no:
        xor     eax, eax
        mov     rsi, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; astra_alloc(rcx = bytes) -> rax (16-byte aligned, zeroed, or 0)
; ---------------------------------------------------------------------------
astra_alloc:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        call    GetProcessHeap
        test    rax, rax
        jz      .fail
        mov     rcx, rax
        mov     edx, 8                    ; HEAP_ZERO_MEMORY
        mov     r8, [rbp-8]
        call    HeapAlloc
        leave
        ret
.fail:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; astra_free(rcx = pointer)
; ---------------------------------------------------------------------------
astra_free:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        test    rcx, rcx
        jz      .done
        mov     [rbp-8], rcx
        call    GetProcessHeap
        mov     rcx, rax
        xor     edx, edx
        mov     r8, [rbp-8]
        call    HeapFree
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; astra_set_target(rcx = 1 stdout / 2 stderr)
; ---------------------------------------------------------------------------
astra_set_target:
        mov     [rt_target], rcx
        ret

; ---------------------------------------------------------------------------
; astra_div_zero() -- integer division by zero: message on stderr, exit 101.
; Never returns.
; ---------------------------------------------------------------------------
astra_bounds_fail:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     qword [rt_target], 2
        lea     rsi, [rel rt_bounds]
        jmp     rt_fatal

astra_shift_range:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     qword [rt_target], 2
        lea     rsi, [rel rt_shiftrange]
        jmp     rt_fatal

astra_div_zero:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     qword [rt_target], 2
        lea     rsi, [rel rt_divzero]
rt_fatal:
        xor     edx, edx
.len:
        cmp     byte [rsi+rdx], 0
        je      .emit
        inc     rdx
        jmp     .len
.emit:
        mov     rcx, rsi
        call    astra_print_str
        mov     ecx, 101
        jmp     hs_leave

; ---------------------------------------------------------------------------
; astra_panic() -- unrecoverable runtime error (no unwinding in stage 1).
; ---------------------------------------------------------------------------
astra_panic:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     qword [rt_target], 2
        lea     rcx, [rel rt_panic]
        mov     rdx, 23
        call    astra_print_str
        mov     ecx, 101
        jmp     hs_leave

; ===========================================================================
;  Heap behind `new` / `delete` (docs/POINTER_DESIGN.md)
;
;  Every block is recorded by address in rt_htab, so astra_hfree never reads
;  through the pointer it is given.  Single-threaded.
; ===========================================================================

; ---------------------------------------------------------------------------
; astra_halloc(rcx = size in bytes) -> rax = zeroed, 16-byte aligned block.
; Never returns null: over the cap, or if the block or the table cannot be
; allocated, it prints "astra: out of memory" and exits 101.
; ---------------------------------------------------------------------------
astra_halloc:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rax, HEAP_CAP
        sub     rax, [rt_hbytes]
        cmp     rcx, rax                  ; unsigned: huge sizes fail too
        ja      rt_heap_oom
        call    rt_hreserve               ; first, so failure leaks nothing
        mov     rcx, [rbp-8]
        call    rt_zalloc
        test    rax, rax
        jz      rt_heap_oom
        mov     rcx, rax
        call    rt_hfind                  ; rax = slot, rcx kept
        cmp     qword [rax], 0
        jne     .known                    ; address of a deleted block, reused
        inc     qword [rt_hused]
.known:
        mov     [rax], rcx
        mov     rdx, [rbp-8]
        mov     [rax+8], rdx
        add     [rt_hbytes], rdx
        inc     qword [rt_hlive]
        mov     rax, rcx
        leave
        ret

; ---------------------------------------------------------------------------
; astra_hfree(rcx = pointer).  Null does nothing.  A deleted block whose
; address is not yet reused: "astra: double delete".  Anything else not
; returned by astra_halloc: "astra: invalid delete".  Both exit 101.
; ---------------------------------------------------------------------------
astra_hfree:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        test    rcx, rcx
        jz      .done
        cmp     qword [rt_hcap], 0
        je      .invalid
        mov     [rbp-8], rcx
        call    rt_hfind
        cmp     qword [rax], 0
        je      .invalid
        mov     rdx, [rax+8]
        cmp     rdx, -1
        je      .double
        mov     qword [rax+8], -1
        sub     [rt_hbytes], rdx
        dec     qword [rt_hlive]
        call    GetProcessHeap
        mov     rcx, rax
        xor     edx, edx
        mov     r8, [rbp-8]
        call    HeapFree
.done:
        leave
        ret
.invalid:
        lea     rsi, [rel rt_ifree]
        jmp     rt_die
.double:
        lea     rsi, [rel rt_dfree]
        jmp     rt_die

; ---------------------------------------------------------------------------
; astra_null_deref() -- never returns.
; ---------------------------------------------------------------------------
astra_null_deref:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        lea     rsi, [rel rt_nullptr]
        jmp     rt_die

rt_heap_oom:
        lea     rsi, [rel rt_oom]
; rsi = message; rsp must be 16-byte aligned with 32 bytes of shadow space
rt_die:
        mov     qword [rt_target], 2
        jmp     rt_fatal

; rt_zalloc(rcx = bytes) -> rax = zeroed block, or 0
rt_zalloc:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    GetProcessHeap
        test    rax, rax
        jz      .done
        mov     rcx, rax
        mov     edx, 8                    ; HEAP_ZERO_MEMORY
        mov     r8, [rbp-8]
        call    HeapAlloc
.done:
        leave
        ret

; rt_hfind(rcx = address, nonzero) -> rax = its slot, else the empty slot
; where it belongs.  Needs rt_hcap > 0.  Leaf; clobbers rax, rdx, r8, r9.
rt_hfind:
        mov     rax, rcx
        shr     rax, 4
        mov     rdx, 0x9E3779B97F4A7C15
        imul    rax, rdx
        shr     rax, 32
        mov     r8, [rt_hcap]
        dec     r8
        mov     r9, [rt_htab]
.probe:
        and     rax, r8
        mov     rdx, rax
        shl     rdx, 4
        add     rdx, r9
        cmp     [rdx], rcx
        je      .found
        cmp     qword [rdx], 0
        je      .found
        inc     rax
        jmp     .probe
.found:
        mov     rax, rdx
        ret

; rt_hreserve() -- make room for one more entry, keeping load <= 1/2.
; A rebuild keeps deleted addresses (for "double delete") while there are at
; most HEAP_DEAD_MAX of them and drops them all otherwise, so churn cannot
; grow the table without bound.  Fatal if the new table cannot be allocated.
rt_hreserve:
        mov     rax, [rt_hused]
        inc     rax
        add     rax, rax
        cmp     rax, [rt_hcap]
        ja      .grow
        ret
.grow:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14                       ; even count keeps rsp aligned
        sub     rsp, 32
        xor     r13d, r13d                ; r13 = 1: keep deleted entries
        mov     rax, [rt_hused]
        mov     rdx, rax
        sub     rdx, [rt_hlive]           ; deleted entries
        cmp     rdx, HEAP_DEAD_MAX
        ja      .count
        mov     r13d, 1
        jmp     .counted
.count:
        mov     rax, [rt_hlive]
.counted:
        inc     rax
        shl     rax, 2                    ; load <= 1/4 after the rebuild
        mov     ebx, 64
.size:
        cmp     rbx, rax
        jae     .sized
        add     rbx, rbx
        jmp     .size
.sized:
        mov     rcx, rbx
        shl     rcx, 4
        call    rt_zalloc
        test    rax, rax
        jz      rt_heap_oom
        mov     rsi, [rt_htab]            ; old table (0 the first time)
        mov     r12, [rt_hcap]
        mov     [rt_htab], rax
        mov     [rt_hcap], rbx
        mov     qword [rt_hused], 0
        mov     rdi, rsi
.copy:
        test    r12, r12
        jz      .copied
        mov     rcx, [rdi]
        test    rcx, rcx
        jz      .next
        cmp     qword [rdi+8], -1
        jne     .move
        test    r13d, r13d
        jz      .next
.move:
        call    rt_hfind
        mov     [rax], rcx
        mov     rdx, [rdi+8]
        mov     [rax+8], rdx
        inc     qword [rt_hused]
.next:
        add     rdi, 16
        dec     r12
        jmp     .copy
.copied:
        test    rsi, rsi
        jz      .out
        call    GetProcessHeap
        mov     rcx, rax
        xor     edx, edx
        mov     r8, rsi
        call    HeapFree
.out:
        add     rsp, 32
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; ===========================================================================
;  Host services for programs that declare them as
;      extern process __name(...) -> T;
;  They follow the generated code's calling convention (rcx rdx r8 r9, result
;  in rax) and keep rbx, rsi, rdi, r12-r15. A String is a pointer to
;  { length: 8 bytes, bytes... }; null reads as "". Strings made here are
;  never freed: the programs that need them end soon after.
; ===========================================================================
extern GetCommandLineA
extern CreateFileA
extern ReadFile
extern CloseHandle
extern GetFileSizeEx
extern CreateProcessA
extern WaitForSingleObject
extern GetExitCodeProcess
extern GetModuleFileNameA
extern CreateDirectoryA
extern DeleteFileA
extern Sleep
extern GetFileAttributesA
extern MoveFileExA
extern GetEnvironmentVariableA
extern SetEnvironmentVariableA
extern SetFileAttributesA
extern CreateJobObjectA
extern SetInformationJobObject
extern InitializeProcThreadAttributeList
extern UpdateProcThreadAttribute
extern TerminateJobObject
extern QueryInformationJobObject
extern GetFinalPathNameByHandleA
extern SetFilePointer
extern RemoveDirectoryA
extern FindFirstFileW
extern FindNextFileW
extern FindClose
extern TerminateProcess
extern GetCurrentProcessId
extern GetActiveProcessorCount
extern GetCurrentDirectoryA
extern SetCurrentDirectoryA
extern GetTickCount64
extern PeekNamedPipe
extern GetFileAttributesExA
extern ReadConsoleW
extern GetACP
extern GetLocaleInfoW

global astra_fn___argc
global astra_fn___argv
global astra_fn___ok
global astra_fn___read
global astra_fn___write
global astra_fn___len
global astra_fn___at
global astra_fn___sub
global astra_fn___sb_reset
global astra_fn___sb_putc
global astra_fn___sb_puts
global astra_fn___sb_puti
global astra_fn___sb_len
global astra_fn___sb_str
global astra_fn___run
global astra_fn___exit
global astra_fn___self
global astra_fn___mkdir
global astra_fn___remove
global astra_fn___exists
global astra_fn___sleep
global astra_fn___canon
global astra_fn___fmt_float
global astra_fn___concat
global astra_fn___append
global astra_fn___append_to
global astra_fn___spaced
global astra_fn___text_int
global astra_fn___text_bool
global astra_fn___text_char
global astra_fn___read_line
global astra_fn___open
global astra_fn___fread
global astra_fn___fwrite
global astra_fn___close
global astra_fn___is_dir
global astra_fn___rmdir
global astra_fn___trunc
global astra_fn___sqrt
global astra_fn___chr
global astra_fn___ord
global astra_fn___mem_new
global astra_fn___mem_at
global astra_fn___mem_new_s
global astra_fn___mem_at_s
global astra_fn___rename
global astra_fn___lock
global astra_fn___unlock
global astra_fn___list
global astra_fn___run_to
global astra_fn___ticks
global astra_fn___getenv
global astra_fn___setenv
global astra_fn___attributes
global astra_fn___unprotect
global astra_fn___write_limit
global astra_fn___args_after
global astra_fn___catch
global astra_fn___uncatch
global astra_fn___capture
global astra_fn___arena
global astra_fn___arena_size
global astra_fn___arena_reset
global astra_fn___stdin_wait
global astra_fn___stdin_read
global astra_fn___send
global astra_fn___stamp
global astra_fn___recode
global astra_fn___ansi_page
global astra_fn___prog_start
global astra_fn___prog_wait
global astra_fn___prog_code
global astra_fn___prog_id
global astra_fn___prog_stop
global astra_fn___my_id
global astra_fn___cpus
global astra_fn___cwd
global astra_fn___chdir

section .bss
hs_ok:          resq 1
hs_argc:        resq 1
hs_argv:        resq HS_MAXARG          ; Strings
hs_argend:      resq HS_MAXARG          ; where each ended on the command line
hs_lock:        resq 4                  ; handles of the lock files, the last one first
hs_wlimit:      resq 1                  ; __write_limit for the next __run_to, 0 = none
hs_parsed:      resq 1
hs_capture:     resq 1                  ; 1 + the builder that gets the output, 0: none
hs_catch:       resq 1                  ; so many __catch wait for an error
hs_jump:        resb 240*HS_NCATCH      ; their registers
hs_arena:       resq 1                  ; the arena new Strings go to
hs_ar_block:    resq HS_NARENA          ; its newest block
hs_ar_used:     resq HS_NARENA
hs_sb_ptr:      resq HS_NSB
hs_sb_len:      resq HS_NSB
hs_sb_cap:      resq HS_NSB
hs_files:       resq HS_NFILE           ; Win32 handles, 0 = free
hs_file_no:     resq HS_NFILE           ; the number the program has for it
hs_file_last:   resq 1
hs_prog:        resq HS_NPROC           ; process handles, 0 = ended or never used
hs_prog_job:    resq HS_NPROC
hs_prog_no:     resq HS_NPROC           ; the number the program has for it
hs_prog_id:     resq HS_NPROC
hs_prog_code:   resq HS_NPROC
hs_prog_last:   resq 1
hs_in_pos:      resd 1                  ; buffered standard input
hs_in_len:      resd 1
hs_in_buf:      resb HS_INBUF
hs_in_half:     resd 1
hs_long:        resb UC_PATH_MAX        ; a path from Windows
hs_wide:        resw UC_PATH_MAX/3 + 1
hs_in_wide:     resw HS_INBUF / 3

section .text

; hs_new(rcx = length) -> rax = a String of that length, bytes zero
hs_new:
        cmp     qword [hs_arena], 0
        jne     hs_arena_new
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        add     rcx, 9                  ; a NUL follows, for the Win32 calls
        call    rt_zalloc
        test    rax, rax
        jz      rt_heap_oom
        mov     rcx, [rbp-8]
        mov     [rax], rcx
        leave
        ret

; hs_make(rcx = bytes, rdx = length) -> rax = String copy
hs_make:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rcx, rdx
        call    hs_new
        mov     r8, [rbp-8]
        mov     rdx, [rbp-16]
        xor     ecx, ecx
.copy:
        cmp     rcx, rdx
        jae     .done
        mov     r9b, [r8+rcx]
        mov     [rax+rcx+8], r9b
        inc     rcx
        jmp     .copy
.done:
        leave
        ret

; hs_cstr(rcx = String or null) -> rax = a NUL-terminated copy of its bytes
; (a literal carries no terminator)
hs_cstr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        xor     edx, edx
        test    rcx, rcx
        jz      .make
        mov     rdx, [rcx]
        add     rcx, 8
.make:
        call    hs_make
        add     rax, 8
        leave
        ret

; hs_path(rcx = String or null) -> rax = the same, a path to give to Windows
hs_path:
        sub     rsp, 40
        call    hs_cstr
        mov     rcx, rax
        add     rsp, 40
        jmp     uc_path

; hs_command(rcx = String) -> rax = a NUL-terminated command line; rdx = 0, or the program
; when its full path is too long for a command line: CreateProcess takes it by itself
hs_command:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 32
        call    hs_cstr
        mov     rbx, rax
        mov     rsi, rax                ; the name of the program: rsi .. rdi
        mov     dl, ' '
        cmp     byte [rsi], '"'
        jne     .find
        inc     rsi
        mov     dl, '"'
.find:
        mov     rdi, rsi
        xor     ecx, ecx                ; 1: it has a folder in it, so it is not looked for
.next:
        mov     al, [rdi]
        test    al, al
        jz      .end
        cmp     al, dl
        je      .end
        inc     rdi
        cmp     al, '\'
        je      .folder
        cmp     al, '/'
        jne     .next
.folder:
        mov     ecx, 1
        jmp     .next
.end:
        xor     edx, edx
        test    ecx, ecx
        jz      .out
        mov     r12b, [rdi]
        mov     byte [rdi], 0
        mov     rcx, rsi
        call    uc_path
        mov     [rdi], r12b
        xor     edx, edx
        cmp     rax, rsi
        je      .out
        mov     rdx, rax                ; `.exe` belongs to it, whether written or not
        mov     rcx, rax
.length:
        inc     rcx
        cmp     byte [rcx], 0
        jne     .length
        mov     eax, [rcx-4]
        or      eax, 0x20202000
        cmp     eax, '.exe'
        je      .out
        mov     dword [rcx], '.exe'
        mov     byte [rcx+4], 0
.out:
        mov     rax, rbx
        add     rsp, 32
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; split the command line as Windows programs do: spaces separate, double quotes group;
; of backslashes in front of a quote two mean one, and one left over makes the quote
; literal. Elsewhere a backslash is a backslash.
hs_parse:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 4128
        test    [rsp+4096], eax         ; probe: the frame exceeds a page
        cmp     qword [hs_parsed], 0
        jne     .out
        mov     qword [hs_parsed], 1
        call    GetCommandLineA
        mov     rsi, rax
.skip:
        mov     al, [rsi]
        cmp     al, ' '
        je      .sp
        cmp     al, 9
        je      .sp
        test    al, al
        jz      .out
        cmp     qword [hs_argc], HS_MAXARG
        jae     .out
        xor     r12d, r12d              ; length
        xor     ebx, ebx                ; inside quotes
        lea     rdi, [rsp+32]
.char:
        mov     al, [rsi]
        test    al, al
        jz      .end
        test    ebx, ebx
        jnz     .notsep
        cmp     al, ' '
        je      .end
        cmp     al, 9
        je      .end
.notsep:
        cmp     al, '\'
        jne     .noesc
        mov     rcx, rsi
.slashes:
        inc     rcx
        cmp     byte [rcx], '\'
        je      .slashes
        mov     rdx, rcx
        sub     rdx, rsi
        mov     rsi, rcx
        xor     r8d, r8d                ; is the quote literal?
        cmp     byte [rcx], '"'
        jne     .put
        mov     r8d, edx
        and     r8d, 1
        shr     rdx, 1
.put:
        test    rdx, rdx
        jz      .put_all
        dec     rdx
        cmp     r12d, 4000
        jae     .put
        mov     byte [rdi+r12], '\'
        inc     r12d
        jmp     .put
.put_all:
        test    r8d, r8d
        jz      .char
        mov     al, '"'
        jmp     .take
.noesc:
        cmp     al, '"'
        jne     .take
        xor     ebx, 1
        inc     rsi
        jmp     .char
.take:
        cmp     r12d, 4000
        jae     .next
        mov     [rdi+r12], al
        inc     r12d
.next:
        inc     rsi
        jmp     .char
.end:
        mov     rcx, rdi
        mov     edx, r12d
        call    hs_make
        mov     rcx, [hs_argc]
        lea     rdx, [hs_argv]
        mov     [rdx+rcx*8], rax
        lea     rdx, [hs_argend]
        mov     [rdx+rcx*8], rsi
        inc     qword [hs_argc]
        jmp     .skip
.sp:
        inc     rsi
        jmp     .skip
.out:
        add     rsp, 4128
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

astra_fn___argc:
        sub     rsp, 40
        call    hs_parse
        mov     rax, [hs_argc]
        add     rsp, 40
        ret

astra_fn___argv:                        ; (i) -> String
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    hs_parse
        mov     rcx, [rbp-8]
        xor     eax, eax
        cmp     rcx, [hs_argc]
        jae     .done                   ; negative indexes are large unsigned
        lea     rdx, [hs_argv]
        mov     rax, [rdx+rcx*8]
.done:
        leave
        ret

astra_fn___args_after:                  ; (i) -> the command line after argument i, as typed
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    hs_parse
        mov     rcx, [rbp-8]
        xor     eax, eax
        cmp     rcx, [hs_argc]
        jae     .done
        lea     rdx, [hs_argend]
        mov     rcx, [rdx+rcx*8]
        xor     edx, edx
.len:
        cmp     byte [rcx+rdx], 0
        je      .make
        inc     rdx
        jmp     .len
.make:
        call    hs_make
.done:
        leave
        ret

astra_fn___ok:                          ; () -> Bool: did the last file call work
        mov     rax, [hs_ok]
        ret

astra_fn___read:                        ; (path) -> String
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     qword [hs_ok], 0
        call    hs_path
        mov     rcx, rax
        mov     edx, 0x80000000         ; GENERIC_READ
        mov     r8d, 1                  ; share read
        xor     r9d, r9d
        mov     qword [rsp+32], 3       ; OPEN_EXISTING
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     rbx, rax
        mov     rcx, rax
        lea     rdx, [rbp-24]
        call    GetFileSizeEx
        test    eax, eax
        jz      .close_fail
        mov     rax, [rbp-24]
        cmp     rax, 0x4000000          ; 64 MiB
        ja      .close_fail
        mov     rcx, rax
        call    hs_new
        mov     rsi, rax
        mov     rcx, rbx
        lea     rdx, [rax+8]
        mov     r8, [rbp-24]
        lea     r9, [rbp-32]
        mov     qword [rbp-32], 0
        mov     qword [rsp+32], 0
        call    ReadFile
        test    eax, eax
        jz      .close_fail
        mov     eax, [rbp-32]
        mov     [rsi], rax
        mov     rcx, rbx
        call    CloseHandle
        mov     qword [hs_ok], 1
        mov     rax, rsi
        jmp     .out
.close_fail:
        mov     rcx, rbx
        call    CloseHandle
.fail:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        leave
        ret

astra_fn___write:                       ; (path, data) -> Bool
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], rdx
        mov     qword [hs_ok], 0
        call    hs_path
        mov     rcx, rax
        mov     edx, 0x40000000         ; GENERIC_WRITE
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+32], 2       ; CREATE_ALWAYS
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     rbx, rax
        mov     rdx, [rbp-16]
        xor     r8d, r8d
        test    rdx, rdx
        jz      .empty
        mov     r8, [rdx]
        add     rdx, 8
.empty:
        mov     [rbp-24], r8
        mov     rcx, rbx
        lea     r9, [rbp-32]
        mov     qword [rbp-32], 0
        mov     qword [rsp+32], 0
        call    WriteFile
        mov     [rbp-40], eax
        mov     rcx, rbx
        call    CloseHandle
        cmp     dword [rbp-40], 0
        je      .fail
        mov     eax, [rbp-32]
        cmp     rax, [rbp-24]
        jne     .fail
        mov     qword [hs_ok], 1
.fail:
        mov     rax, [hs_ok]
        mov     rbx, [rbp-8]
        leave
        ret

astra_fn___len:                         ; (s) -> Int
        xor     eax, eax
        test    rcx, rcx
        jz      .done
        mov     rax, [rcx]
.done:
        ret

astra_fn___at:                          ; (s, i) -> byte, or -1 outside s
        mov     rax, -1
        test    rcx, rcx
        jz      .done
        cmp     rdx, [rcx]
        jae     .done
        movzx   eax, byte [rcx+rdx+8]
.done:
        ret

astra_fn___sub:                         ; (s, start, n) -> String, clamped to s
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        xor     eax, eax
        test    rcx, rcx
        jz      .done
        mov     rax, [rcx]
        test    rdx, rdx
        jge     .lo
        xor     edx, edx
.lo:
        cmp     rdx, rax
        jle     .hi
        mov     rdx, rax
.hi:
        sub     rax, rdx                ; bytes available
        test    r8, r8
        jge     .pos
        xor     r8d, r8d
.pos:
        cmp     r8, rax
        jle     .len
        mov     r8, rax
.len:
        lea     rcx, [rcx+rdx+8]
        mov     rdx, r8
        call    hs_make
.done:
        leave
        ret

; ---- string builders: handles 0 .. HS_NSB-1; a bad handle ends the program
astra_fn___sb_reset:                    ; (h)
        cmp     rcx, HS_NSB
        jae     hs_bad_sb
        lea     rax, [hs_sb_len]
        mov     qword [rax+rcx*8], 0
        xor     eax, eax
        ret

hs_bad_sb:
        sub     rsp, 40
        jmp     astra_bounds_fail

; hs_reserve(rcx = handle, rdx = bytes to add) -> rax = where they go
hs_reserve:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 48
        cmp     rcx, HS_NSB
        jae     hs_bad_sb
        mov     rbx, rcx
        lea     rax, [hs_sb_len]
        mov     r12, [rax+rbx*8]
        add     r12, rdx                ; new length
        lea     rax, [hs_sb_cap]
        cmp     r12, [rax+rbx*8]
        jbe     .room
        mov     rsi, [rax+rbx*8]
        test    rsi, rsi
        jnz     .grow
        mov     esi, 4096
.grow:
        add     rsi, rsi
        cmp     rsi, r12
        jb      .grow
        mov     rcx, rsi
        call    rt_zalloc
        test    rax, rax
        jz      rt_heap_oom
        mov     rdi, rax
        lea     rax, [hs_sb_ptr]
        mov     r8, [rax+rbx*8]
        lea     rax, [hs_sb_len]
        mov     r9, [rax+rbx*8]
        xor     ecx, ecx
.copy:
        cmp     rcx, r9
        jae     .copied
        mov     al, [r8+rcx]
        mov     [rdi+rcx], al
        inc     rcx
        jmp     .copy
.copied:
        test    r8, r8
        jz      .set
        mov     [rsp+32], r8
        call    GetProcessHeap
        mov     rcx, rax
        xor     edx, edx
        mov     r8, [rsp+32]
        call    HeapFree
.set:
        lea     rax, [hs_sb_ptr]
        mov     [rax+rbx*8], rdi
        lea     rax, [hs_sb_cap]
        mov     [rax+rbx*8], rsi
.room:
        lea     rax, [hs_sb_len]
        mov     rcx, [rax+rbx*8]
        mov     [rax+rbx*8], r12
        lea     rax, [hs_sb_ptr]
        mov     rax, [rax+rbx*8]
        add     rax, rcx
        add     rsp, 48
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

astra_fn___sb_putc:                     ; (h, byte)
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        mov     edx, 1
        call    hs_reserve
        mov     cl, [rbp-8]
        mov     [rax], cl
        xor     eax, eax
        leave
        ret

; hs_append(rcx = handle, rdx = bytes, r8 = count)
hs_append:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        mov     [rbp-16], r8
        mov     rdx, r8
        call    hs_reserve
        mov     r8, [rbp-8]
        xor     ecx, ecx
.copy:
        cmp     rcx, [rbp-16]
        jae     .done
        mov     dl, [r8+rcx]
        mov     [rax+rcx], dl
        inc     rcx
        jmp     .copy
.done:
        xor     eax, eax
        leave
        ret

astra_fn___sb_puts:                     ; (h, s)
        test    rdx, rdx
        jz      .empty
        mov     r8, [rdx]
        add     rdx, 8
        jmp     hs_append
.empty:
        xor     r8d, r8d
        jmp     hs_append

astra_fn___sb_puti:                     ; (h, v) in decimal
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx            ; handle
        mov     [rbp-16], rdx           ; value
        mov     rax, rdx
        lea     r9, [rbp-24]            ; digits are written backwards below this
        xor     r10d, r10d              ; count
        mov     r11d, 10
        test    rax, rax
        jns     .digit
        neg     rax                     ; MIN stays MIN, read as unsigned
.digit:
        xor     edx, edx
        div     r11
        add     dl, '0'
        dec     r9
        mov     [r9], dl
        inc     r10d
        test    rax, rax
        jnz     .digit
        cmp     qword [rbp-16], 0
        jge     .put
        dec     r9
        mov     byte [r9], '-'
        inc     r10d
.put:
        mov     rdx, r9
        mov     rcx, [rbp-8]
        mov     r8d, r10d
        call    hs_append
        leave
        ret

astra_fn___sb_len:                      ; (h) -> Int
        cmp     rcx, HS_NSB
        jae     hs_bad_sb
        lea     rax, [hs_sb_len]
        mov     rax, [rax+rcx*8]
        ret

astra_fn___sb_str:                      ; (h) -> String copy of the contents
        cmp     rcx, HS_NSB
        jae     hs_bad_sb
        lea     rax, [hs_sb_len]
        mov     rdx, [rax+rcx*8]
        lea     rax, [hs_sb_ptr]
        mov     rcx, [rax+rcx*8]
        jmp     hs_make

astra_fn___run:                         ; (command line) -> exit code, -1: not started
        push    rbp
        mov     rbp, rsp
        sub     rsp, 320
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     [rbp-24], rdi
        call    hs_command
        mov     rbx, rax
        mov     r10, rdx
        lea     rdi, [rbp-160]          ; STARTUPINFOA (104 bytes)
        xor     eax, eax
        mov     ecx, 13
        rep     stosq
        mov     dword [rbp-160], 104
        lea     rdi, [rbp-192]          ; PROCESS_INFORMATION (24 bytes)
        mov     ecx, 3
        rep     stosq
        mov     rcx, r10
        mov     rdx, rbx                ; CreateProcessA may edit its copy
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+32], 1       ; inherit handles
        mov     qword [rsp+40], 0
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        lea     rax, [rbp-160]
        mov     [rsp+64], rax
        lea     rax, [rbp-192]
        mov     [rsp+72], rax
        call    CreateProcessA
        test    eax, eax
        jz      .fail
        mov     rcx, [rbp-192]
        mov     edx, -1
        call    WaitForSingleObject
        mov     rcx, [rbp-192]
        lea     rdx, [rbp-200]
        mov     qword [rbp-200], 0
        call    GetExitCodeProcess
        mov     rcx, [rbp-192]
        call    CloseHandle
        mov     rcx, [rbp-184]
        call    CloseHandle
        mov     eax, [rbp-200]
        jmp     .out
.fail:
        mov     rax, -1
.out:
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        mov     rdi, [rbp-24]
        leave
        ret

astra_fn___exit:                        ; (code)
; end with exit code ecx, or go back to __catch when there is one
hs_leave:
        cmp     qword [hs_catch], 0
        jne     .back
        and     rsp, -16
        sub     rsp, 32
        call    ExitProcess
.back:
        lea     eax, [rcx+1]
        dec     qword [hs_catch]
        imul    rdx, [hs_catch], 240
        lea     rcx, [hs_jump]
        add     rcx, rdx
        mov     rbx, [rcx]
        mov     rsi, [rcx+8]
        mov     rdi, [rcx+16]
        mov     rbp, [rcx+24]
        mov     r12, [rcx+32]
        mov     r13, [rcx+40]
        mov     r14, [rcx+48]
        mov     r15, [rcx+56]
        movups  xmm6, [rcx+80]
        movups  xmm7, [rcx+96]
        movups  xmm8, [rcx+112]
        movups  xmm9, [rcx+128]
        movups  xmm10, [rcx+144]
        movups  xmm11, [rcx+160]
        movups  xmm12, [rcx+176]
        movups  xmm13, [rcx+192]
        movups  xmm14, [rcx+208]
        movups  xmm15, [rcx+224]
        mov     rsp, [rcx+64]
        cld
        jmp     [rcx+72]

; ---- for the language server (docs/LSP.md), which has to go on after an error ----
; () -> 0. Afterwards __exit(n), and every error that would end the program with a
; message, comes back to this place instead, once, with the result n + 1. The
; function that called __catch must still be running then: __uncatch before it ends.
; They nest, up to HS_NCATCH deep; an error goes to the innermost.
astra_fn___catch:
        cmp     qword [hs_catch], HS_NCATCH
        jae     hs_bad_sb
        imul    rdx, [hs_catch], 240
        lea     rcx, [hs_jump]
        add     rcx, rdx
        mov     [rcx], rbx
        mov     [rcx+8], rsi
        mov     [rcx+16], rdi
        mov     [rcx+24], rbp
        mov     [rcx+32], r12
        mov     [rcx+40], r13
        mov     [rcx+48], r14
        mov     [rcx+56], r15
        lea     rax, [rsp+8]
        mov     [rcx+64], rax
        mov     rax, [rsp]
        mov     [rcx+72], rax
        movups  [rcx+80], xmm6
        movups  [rcx+96], xmm7
        movups  [rcx+112], xmm8
        movups  [rcx+128], xmm9
        movups  [rcx+144], xmm10
        movups  [rcx+160], xmm11
        movups  [rcx+176], xmm12
        movups  [rcx+192], xmm13
        movups  [rcx+208], xmm14
        movups  [rcx+224], xmm15
        inc     qword [hs_catch]
        xor     eax, eax
        ret

astra_fn___uncatch:                     ; ()
        cmp     qword [hs_catch], 0
        je      .none
        dec     qword [hs_catch]
.none:
        xor     eax, eax
        ret

; (h) what io.print and its kin write, to either stream, goes to string builder h
; from now on; -1: to the streams again
astra_fn___capture:
        inc     rcx
        mov     [hs_capture], rcx
        xor     eax, eax
        ret

; (n) new Strings are made in arena n (1 to 7) from now on; 0: each by itself, for
; as long as the program runs
astra_fn___arena:
        and     ecx, HS_NARENA-1
        mov     [hs_arena], rcx
        xor     eax, eax
        ret

astra_fn___arena_size:                  ; (n) -> bytes of the Strings in it
        and     ecx, HS_NARENA-1
        lea     rax, [hs_ar_used]
        mov     rax, [rax+rcx*8]
        ret

; (n) all Strings of arena n are gone; the first block of memory is kept
astra_fn___arena_reset:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        sub     rsp, 32
        and     ecx, HS_NARENA-1
        mov     rbx, rcx
        lea     rax, [hs_ar_used]
        mov     qword [rax+rbx*8], 0
        lea     rax, [hs_ar_block]
        mov     rcx, [rax+rbx*8]
        test    rcx, rcx
        jz      .done
.free:
        mov     rsi, [rcx]              ; the one before
        test    rsi, rsi
        jz      .first
        call    astra_free
        mov     rcx, rsi
        jmp     .free
.first:
        lea     rax, [hs_ar_block]
        mov     [rax+rbx*8], rcx
        mov     qword [rcx+16], 32      ; nothing used but the header
.done:
        xor     eax, eax
        add     rsp, 32
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; hs_arena_new(rcx = length) -> rax = a String of that length, bytes zero, in the
; current arena. A block: +0 the block before, +8 its size, +16 bytes used.
hs_arena_new:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 48
        mov     r12, rcx
        lea     rsi, [rcx+9+15]         ; length, text, NUL
        and     rsi, -16
        mov     rbx, [hs_arena]
        lea     rax, [hs_ar_used]
        add     [rax+rbx*8], rsi
        lea     rax, [hs_ar_block]
        mov     rdi, [rax+rbx*8]
        test    rdi, rdi
        jz      .more
        mov     rax, [rdi+16]
        add     rax, rsi
        cmp     rax, [rdi+8]
        jbe     .room
.more:
        lea     rcx, [rsi+32]
        cmp     rcx, HS_ARENA_BLOCK
        jae     .size
        mov     ecx, HS_ARENA_BLOCK
.size:
        mov     [rbp-40], rcx
        call    rt_zalloc
        test    rax, rax
        jz      rt_heap_oom
        mov     [rax], rdi
        mov     rcx, [rbp-40]
        mov     [rax+8], rcx
        mov     qword [rax+16], 32
        mov     rdi, rax
        lea     rcx, [hs_ar_block]
        mov     [rcx+rbx*8], rdi
.room:
        mov     rdx, [rdi+16]
        add     [rdi+16], rsi
        lea     rdx, [rdi+rdx]
        mov     rdi, rdx
        mov     rcx, rsi
        shr     rcx, 3
        xor     eax, eax
        rep stosq
        mov     rax, rdx
        mov     [rax], r12
        add     rsp, 48
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; (milliseconds) -> Bool: is there standard input, or its end? Waits that long.
astra_fn___stdin_wait:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        sub     rsp, 64
        mov     eax, [hs_in_pos]
        cmp     eax, [hs_in_len]
        jb      .yes
        mov     rbx, rcx
        call    GetTickCount64
        add     rbx, rax
.look:
        mov     ecx, -10
        call    GetStdHandle
        mov     rcx, rax
        xor     edx, edx
        xor     r8d, r8d
        xor     r9d, r9d
        lea     rax, [rbp-24]
        mov     dword [rax], 0
        mov     [rsp+32], rax
        mov     qword [rsp+40], 0
        call    PeekNamedPipe
        test    eax, eax
        jz      .yes                    ; closed, or no pipe: reading does not wait
        cmp     dword [rbp-24], 0
        jne     .yes
        call    GetTickCount64
        cmp     rax, rbx
        jge     .no
        mov     ecx, 1
        call    Sleep
        jmp     .look
.yes:
        mov     eax, 1
        jmp     .out
.no:
        xor     eax, eax
.out:
        add     rsp, 64
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; (n) -> the next n bytes of standard input, after what __read_line took; fewer, and
; __ok is false, at its end
astra_fn___stdin_read:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 64
        xor     eax, eax
        test    rcx, rcx
        cmovs   rcx, rax
        mov     rbx, rcx                ; wanted
        call    hs_new
        mov     r12, rax
        xor     edi, edi                ; read
        mov     eax, [hs_in_pos]
.refilled:
        lea     rdx, [hs_in_buf]
.held:
        cmp     rdi, rbx
        jae     .took
        cmp     eax, [hs_in_len]
        jae     .took
        mov     cl, [rdx+rax]
        mov     [r12+rdi+8], cl
        inc     eax
        inc     rdi
        jmp     .held
.took:
        mov     [hs_in_pos], eax
.next:
        cmp     rdi, rbx
        jae     .done
        mov     ecx, -10
        call    GetStdHandle
        mov     [rbp-48], rax
        mov     rcx, rax
        lea     rdx, [rbp-40]
        call    GetConsoleMode
        test    eax, eax
        jz      .bytes
        call    hs_fill
        test    eax, eax
        jz      .done
        xor     eax, eax
        jmp     .refilled
.bytes:
        mov     rcx, [rbp-48]
        lea     rdx, [r12+rdi+8]
        mov     r8, rbx
        sub     r8, rdi
        mov     eax, 0x100000
        cmp     r8, rax
        cmova   r8, rax
        lea     r9, [rbp-40]
        mov     dword [r9], 0
        mov     qword [rsp+32], 0
        call    ReadFile
        test    eax, eax
        jz      .done
        mov     eax, [rbp-40]
        test    eax, eax
        jz      .done
        add     rdi, rax
        jmp     .next
.done:
        mov     [r12], rdi
        xor     eax, eax
        cmp     rdi, rbx
        sete    al
        mov     [hs_ok], rax
        mov     rax, r12
        add     rsp, 64
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

astra_fn___send:                        ; (s) -> Bool: written to standard output, also under __capture
        mov     eax, 1
        test    rcx, rcx
        jz      .out
        mov     r8, [rcx]
        lea     rdx, [rcx+8]
        xor     ecx, ecx
        jmp     uc_write
.out:
        ret

; (path) -> a number that changes when the file is written (from its time and size),
; 0: there is no such file
astra_fn___stamp:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        call    hs_path
        mov     rcx, rax
        xor     edx, edx                ; GetFileExInfoStandard
        lea     r8, [rbp-40]
        call    GetFileAttributesExA
        test    eax, eax
        jz      .out
        mov     rax, [rbp-20]           ; time of the last write
        mov     edx, [rbp-8]            ; size
        rol     rdx, 40
        xor     rax, rdx
        or      rax, 1
.out:
        leave
        ret

; () -> the ANSI code page of Windows: what a program without a manifest opens files with
astra_fn___ansi_page:
        sub     rsp, 56
        mov     dword [rsp+40], 0
        mov     ecx, 0x800              ; LOCALE_SYSTEM_DEFAULT
        mov     edx, 0x20001004         ; its ANSI code page, as a number
        lea     r8, [rsp+40]
        mov     r9d, 2
        call    GetLocaleInfoW
        mov     eax, [rsp+40]
        add     rsp, 56
        ret

; (s, code page, code page) -> s in the second one (0: that of file names here,
; 65001: UTF-8); __ok is false when it has something the other lacks
astra_fn___recode:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 80
        mov     qword [hs_ok], 1
        xor     eax, eax
        test    rcx, rcx
        jz      .out
        mov     rbx, rcx
        mov     rax, rcx
        cmp     qword [rcx], 0
        je      .out
        mov     [rbp-40], rdx
        mov     r12, r8
        mov     qword [hs_ok], 0
        call    GetACP
        cmp     dword [rbp-40], 0       ; 0 is the one of file names
        jne     .from
        mov     [rbp-40], eax
.from:
        test    r12d, r12d
        cmovz   r12d, eax
        mov     rcx, [rbx]
        add     rcx, rcx
        call    hs_new                  ; UTF-16 is at most twice as long
        mov     rsi, rax
        mov     rcx, [rbp-40]
        xor     edx, edx
        cmp     ecx, 65001
        jne     .wide
        mov     edx, 8                  ; MB_ERR_INVALID_CHARS
.wide:
        lea     r8, [rbx+8]
        mov     r9, [rbx]
        lea     rax, [rsi+8]
        mov     [rsp+32], rax
        mov     rax, [rbx]
        mov     [rsp+40], rax
        call    MultiByteToWideChar
        test    eax, eax
        jz      .fail
        mov     ebx, eax
        lea     rcx, [rax+rax*2]
        call    hs_new
        mov     rdi, rax
        mov     rcx, r12
        xor     edx, edx
        lea     r8, [rsi+8]
        mov     r9d, ebx
        lea     rax, [rdi+8]
        mov     [rsp+32], rax
        lea     rax, [rbx+rbx*2]
        mov     [rsp+40], rax
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        mov     dword [rbp-44], 0
        cmp     r12d, 65001
        je      .narrow
        mov     edx, 0x400              ; WC_NO_BEST_FIT_CHARS
        lea     rax, [rbp-44]
        mov     [rsp+56], rax
.narrow:
        call    WideCharToMultiByte
        mov     [rdi], rax
        cmp     dword [rbp-44], 0
        jne     .made
        test    eax, eax
        jz      .made
        mov     qword [hs_ok], 1
.made:
        mov     rax, rdi
        jmp     .out
.fail:
        xor     eax, eax
.out:
        add     rsp, 80
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

astra_fn___self:                        ; () -> path of this executable
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        xor     ecx, ecx
        lea     rdx, [hs_long]
        mov     r8d, UC_PATH_MAX
        call    GetModuleFileNameA
        lea     rcx, [hs_long]
        mov     edx, eax
        cmp     word [rcx], '\\'        ; a program that was started with the long form
        jne     .short
        cmp     word [rcx+2], '?\'
        jne     .short
        cmp     word [rcx+4], 'UN'      ; \\?\UNC\server stays
        je      .short
        add     rcx, 4
        sub     edx, 4
.short:
        call    hs_make
        leave
        ret

astra_fn___mkdir:                       ; (path) -> Bool: the directory is there
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    hs_path
        mov     [rbp-8], rax
        mov     rcx, rax
        xor     edx, edx
        call    CreateDirectoryA
        mov     rcx, [rbp-8]
        call    GetFileAttributesA
        cmp     eax, -1
        je      .no
        shr     eax, 4                  ; FILE_ATTRIBUTE_DIRECTORY
        and     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

astra_fn___remove:                      ; (path) -> Bool: no such file remains
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    hs_path
        mov     [rbp-8], rax
        mov     rcx, rax
        call    DeleteFileA
        mov     rcx, [rbp-8]
        call    GetFileAttributesA
        cmp     eax, -1
        sete    al
        movzx   eax, al
        leave
        ret

; hs_job_limit(rcx = job, edx = its only limits) -> eax = 0 when that failed
hs_job_limit:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 208
        mov     [rbp-8], rdi
        lea     rdi, [rbp-160]          ; JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        xor     eax, eax
        mov     r8, rcx
        mov     ecx, 18
        rep     stosq
        mov     [rbp-160+16], edx
        mov     rcx, r8
        mov     edx, 9
        lea     r8, [rbp-160]
        mov     r9d, 144
        call    SetInformationJobObject
        mov     rdi, [rbp-8]
        leave
        ret

; hs_spawn(rcx = command line, rdx = STARTUPINFOA, r8 = PROCESS_INFORMATION, r9d = job
; limits) -> eax = 1 when the program runs, rdx = the job it is in, or 0. The job is
; there first and the program starts in it: there is no moment at which this program
; could be killed and leave the other one suspended or out of the job.
hs_spawn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 448
        mov     [rbp-8], rsi
        mov     [rbp-16], rdi
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        mov     [rbp-40], r8
        mov     [rbp-48], r9
        xor     ecx, ecx
        xor     edx, edx
        call    CreateJobObjectA
        mov     [rbp-56], rax
        test    rax, rax
        jz      .plain
        mov     rcx, rax
        mov     edx, [rbp-48]
        call    hs_job_limit
        test    eax, eax
        jz      .no_job
        mov     qword [rbp-64], 144     ; the attribute list, for one attribute
        lea     rcx, [rbp-208]
        mov     edx, 1
        xor     r8d, r8d
        lea     r9, [rbp-64]
        call    InitializeProcThreadAttributeList
        test    eax, eax
        jz      .no_job
        lea     rcx, [rbp-208]
        xor     edx, edx
        mov     r8d, 0x2000D            ; PROC_THREAD_ATTRIBUTE_JOB_LIST
        lea     r9, [rbp-56]
        mov     qword [rsp+32], 8
        mov     qword [rsp+40], 0
        mov     qword [rsp+48], 0
        call    UpdateProcThreadAttribute
        test    eax, eax
        jz      .no_job
        mov     rsi, [rbp-32]
        lea     rdi, [rbp-320]          ; STARTUPINFOEXA
        mov     ecx, 13
        rep     movsq
        mov     dword [rbp-320], 112
        lea     rax, [rbp-208]
        mov     [rbp-320+104], rax
        mov     eax, 0x80000            ; EXTENDED_STARTUPINFO_PRESENT
        lea     rdx, [rbp-320]
        call    .create
        test    eax, eax
        jnz     .out
.no_job:                                ; then only the program itself can be stopped
        mov     rcx, [rbp-56]
        call    CloseHandle
        mov     qword [rbp-56], 0
.plain:
        xor     eax, eax
        mov     rdx, [rbp-32]
        call    .create
.out:
        mov     rdx, [rbp-56]
        mov     rsi, [rbp-8]
        mov     rdi, [rbp-16]
        leave
        ret
.create:                                ; eax = flags, rdx = startup information -> eax
        sub     rsp, 88
        mov     [rsp+40], rax
        mov     [rsp+64], rdx
        mov     rcx, [rbp-24]
        call    hs_command
        mov     rcx, rdx
        mov     rdx, rax                ; CreateProcessA may edit its copy
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+32], 1
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        mov     rax, [rbp-40]
        mov     [rsp+72], rax
        call    CreateProcessA
        test    eax, eax
        setne   al
        movzx   eax, al
        add     rsp, 88
        ret

; (command line, stdout file, stderr file, milliseconds) -> exit code (0 to
; 2^32-1), -1: not started, -2: stopped after that time, -3: stopped because it and
; the programs it started wrote more than __write_limit allowed. Standard input is
; empty. "Stopped" includes the programs it started. All of them also end when this
; program is killed meanwhile: Windows ends what is in the job with its last handle.
astra_fn___run_to:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 400
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     [rbp-24], rdi
        mov     [rbp-32], rcx
        mov     [rbp-40], rdx
        mov     [rbp-48], r8
        mov     [rbp-56], r9
        lea     rdi, [rbp-160]          ; STARTUPINFOA
        xor     eax, eax
        mov     ecx, 13
        rep     stosq
        mov     dword [rbp-160], 104
        mov     dword [rbp-100], 0x100  ; STARTF_USESTDHANDLES
        mov     qword [rbp-216], 24     ; SECURITY_ATTRIBUTES: handles are inherited
        mov     qword [rbp-208], 0
        mov     qword [rbp-200], 1
        mov     rcx, [rbp-40]
        mov     edx, 0x40000000
        mov     eax, 2                  ; CREATE_ALWAYS
        call    .file
        mov     [rbp-72], rax
        mov     rcx, [rbp-48]
        mov     edx, 0x40000000
        mov     eax, 2
        call    .file
        mov     [rbp-64], rax
        lea     rcx, [hs_nul]
        call    hs_nul_open
        mov     [rbp-80], rax
        mov     qword [rbp-224], -1
        mov     qword [rbp-232], 0      ; the job
        mov     rax, [hs_wlimit]
        mov     [rbp-240], rax
        mov     qword [hs_wlimit], 0
        cmp     qword [rbp-72], -1
        je      .close
        cmp     qword [rbp-64], -1
        je      .close
        mov     rcx, [rbp-32]
        lea     rdx, [rbp-160]
        lea     r8, [rbp-192]           ; PROCESS_INFORMATION
        mov     r9d, 0x2000             ; JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        call    hs_spawn
        mov     [rbp-232], rdx
        test    eax, eax
        jz      .close
.wait:
        mov     rcx, [rbp-192]
        mov     edx, [rbp-56]
        cmp     qword [rbp-240], 0
        je      .waited
        cmp     edx, 100                ; look at what was written now and then
        jbe     .waited
        mov     edx, 100
.waited:
        mov     [rbp-248], rdx
        call    WaitForSingleObject
        test    eax, eax
        jz      .ended
        mov     qword [rbp-224], -2
        mov     eax, [rbp-248]
        sub     [rbp-56], eax
        jz      .stop
        cmp     qword [rbp-232], 0
        je      .wait
        mov     rcx, [rbp-232]
        mov     edx, 8                  ; JobObjectBasicAndIoAccountingInformation
        lea     r8, [rbp-352]
        mov     r9d, 96
        mov     qword [rsp+32], 0
        call    QueryInformationJobObject
        test    eax, eax
        jz      .wait
        mov     rax, [rbp-352+80]       ; WriteTransferCount
        cmp     rax, [rbp-240]
        jbe     .wait
        mov     qword [rbp-224], -3
.stop:
        mov     rcx, [rbp-232]
        mov     edx, 1
        test    rcx, rcx
        jz      .stop_one
        call    TerminateJobObject
        jmp     .stopped
.stop_one:
        mov     rcx, [rbp-192]
        call    TerminateProcess
.stopped:
        mov     rcx, [rbp-192]
        mov     edx, 5000
        call    WaitForSingleObject
        jmp     .process
.ended:
        mov     rcx, [rbp-192]
        lea     rdx, [rbp-224]
        mov     qword [rbp-224], 0
        call    GetExitCodeProcess
.process:
        mov     rcx, [rbp-192]
        call    CloseHandle
        mov     rcx, [rbp-184]
        call    CloseHandle
        cmp     qword [rbp-232], 0
        je      .close
        mov     rcx, [rbp-232]
        xor     edx, edx                ; what it left running may go on
        call    hs_job_limit
        mov     rcx, [rbp-232]
        call    CloseHandle
.close:
        mov     rbx, 3
        lea     rsi, [rbp-80]
.next:
        mov     rcx, [rsi]
        cmp     rcx, -1
        je      .closed
        call    CloseHandle
.closed:
        add     rsi, 8
        dec     rbx
        jnz     .next
        mov     rax, [rbp-224]
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        mov     rdi, [rbp-24]
        leave
        ret
.file:                                  ; rcx = String, edx = access, eax = disposition
        sub     rsp, 72
        mov     [rsp+32], rax
        mov     [rsp+56], rdx
        call    hs_path
        mov     rcx, rax
        mov     rdx, [rsp+56]
        mov     r8d, 1                  ; others may read
        lea     r9, [rbp-216]
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        add     rsp, 72
        ret
hs_nul_open:                            ; an inheritable handle that reads nothing; rbp as above
        sub     rsp, 72
        mov     edx, 0x80000000
        mov     r8d, 3
        lea     r9, [rbp-216]
        mov     qword [rsp+32], 3
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        add     rsp, 72
        ret

; ---- programs that go on while this one does. A number is a slot of the table plus a
; multiple of HS_NPROC, so that it never means a program started later in that slot.
; When __prog_wait has seen the end, the handles are closed and the slot may be used
; again; until then it still knows the exit code.

; (command line, stdout file, stderr file) -> number, or -1: not started. Without the
; names it has the input and output of this program; with them its input is empty. An
; empty second name: stderr goes to the first file as well.
astra_fn___prog_start:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 304
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     [rbp-24], rdi
        mov     [rbp-32], rcx
        mov     [rbp-40], rdx
        mov     [rbp-48], r8
        mov     rbx, [hs_prog_last]     ; go round, so that exit codes are kept for long
        shr     rbx, 8
        lea     rax, [hs_prog]
        mov     ecx, HS_NPROC
.slot:
        and     ebx, HS_NPROC-1
        cmp     qword [rax+rbx*8], 0
        je      .free
        inc     ebx
        dec     ecx
        jnz     .slot
        mov     rax, -1
        jmp     .out
.free:
        lea     rdi, [rbp-160]          ; STARTUPINFOA, its three handles at the end
        xor     eax, eax
        mov     ecx, 13
        rep     stosq
        mov     dword [rbp-160], 104
        mov     qword [rbp-216], 24     ; SECURITY_ATTRIBUTES: handles are inherited
        mov     qword [rbp-208], 0
        mov     qword [rbp-200], 1
        mov     rsi, -1                 ; the number
        mov     rcx, [rbp-40]
        test    rcx, rcx
        jz      .go
        cmp     qword [rcx], 0
        je      .go
        mov     dword [rbp-100], 0x100  ; STARTF_USESTDHANDLES
        call    .file
        mov     [rbp-72], rax
        mov     [rbp-64], rax
        cmp     rax, -1
        je      .close
        mov     rcx, [rbp-48]
        test    rcx, rcx
        jz      .input
        cmp     qword [rcx], 0
        je      .input
        call    .file
        mov     [rbp-64], rax
        cmp     rax, -1
        je      .close
.input:
        lea     rcx, [hs_nul]
        call    hs_nul_open
        mov     [rbp-80], rax
.go:
        mov     rcx, [rbp-32]
        lea     rdx, [rbp-160]
        lea     r8, [rbp-192]
        xor     r9d, r9d                ; it may go on after the end of this program
        call    hs_spawn
        mov     [rbp-224], rdx
        test    eax, eax
        jz      .close
        mov     rcx, [rbp-184]
        call    CloseHandle
        mov     rcx, [rbp-192]
        lea     rax, [hs_prog]
        mov     [rax+rbx*8], rcx
        mov     rcx, [rbp-224]
        lea     rax, [hs_prog_job]
        mov     [rax+rbx*8], rcx
        mov     ecx, [rbp-176]
        lea     rax, [hs_prog_id]
        mov     [rax+rbx*8], rcx
        mov     rsi, [hs_prog_last]
        add     rsi, HS_NPROC
        mov     [hs_prog_last], rsi
        add     rsi, rbx
        lea     rax, [hs_prog_no]
        mov     [rax+rbx*8], rsi
.close:
        mov     rcx, [rbp-80]
        call    .shut
        mov     rcx, [rbp-72]
        call    .shut
        mov     rcx, [rbp-64]
        cmp     rcx, [rbp-72]
        je      .closed
        call    .shut
.closed:
        mov     rax, rsi
.out:
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        mov     rdi, [rbp-24]
        leave
        ret
.shut:                                  ; rcx = a handle, 0 or -1
        lea     rax, [rcx+1]
        cmp     rax, 1
        jbe     .none
        sub     rsp, 40
        call    CloseHandle
        add     rsp, 40
.none:
        ret
.file:                                  ; rcx = name -> a new file for writing
        sub     rsp, 72
        call    hs_path
        mov     rcx, rax
        mov     edx, 0x40000000
        mov     r8d, 1                  ; others may read
        lea     r9, [rbp-216]
        mov     qword [rsp+32], 2       ; CREATE_ALWAYS
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        add     rsp, 72
        ret

; hs_prog_of(rcx = number) -> rax = the slot, or -1 when the number is not known (any more)
hs_prog_of:
        mov     eax, ecx
        and     eax, HS_NPROC-1
        lea     rdx, [hs_prog_no]
        cmp     [rdx+rax*8], rcx
        jne     .no
        test    rcx, rcx
        jg      .r
.no:
        mov     rax, -1
.r:
        ret

astra_fn___prog_wait:                   ; (number, milliseconds, -1: for ever) -> Bool: it has ended
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], rdx
        call    hs_prog_of
        mov     rbx, rax
        test    rbx, rbx
        js      .ended
        lea     rax, [hs_prog]
        mov     rcx, [rax+rbx*8]
        test    rcx, rcx
        jz      .ended
        mov     edx, [rbp-16]
        call    WaitForSingleObject
        test    eax, eax
        jnz     .runs
        lea     rax, [hs_prog]
        mov     rcx, [rax+rbx*8]
        mov     qword [rbp-24], 0
        lea     rdx, [rbp-24]
        call    GetExitCodeProcess
        mov     rcx, [rbp-24]
        lea     rax, [hs_prog_code]
        mov     [rax+rbx*8], rcx
        lea     rax, [hs_prog]
        mov     rcx, [rax+rbx*8]
        mov     qword [rax+rbx*8], 0
        call    CloseHandle
        lea     rax, [hs_prog_job]
        mov     rcx, [rax+rbx*8]
        test    rcx, rcx
        jz      .ended
        call    CloseHandle
.ended:
        mov     eax, 1
        jmp     .out
.runs:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        leave
        ret

astra_fn___prog_code:                   ; (number) -> exit code, or -1: runs, or not known
        call    hs_prog_of
        test    rax, rax
        js      .r
        lea     rdx, [hs_prog]
        cmp     qword [rdx+rax*8], 0
        jne     .runs
        lea     rdx, [hs_prog_code]
        mov     rax, [rdx+rax*8]
.r:
        ret
.runs:
        mov     rax, -1
        ret

astra_fn___prog_id:                     ; (number) -> the number Windows has for it, or -1
        call    hs_prog_of
        test    rax, rax
        js      .r
        lea     rdx, [hs_prog_id]
        mov     rax, [rdx+rax*8]
.r:
        ret

astra_fn___prog_stop:                   ; (number) ends it and what it started, with exit code 1
        sub     rsp, 40
        call    hs_prog_of
        test    rax, rax
        js      .out
        lea     rdx, [hs_prog]
        cmp     qword [rdx+rax*8], 0
        je      .out
        lea     rcx, [hs_prog_job]
        mov     rcx, [rcx+rax*8]
        test    rcx, rcx
        jz      .one
        mov     edx, 1
        call    TerminateJobObject
        jmp     .out
.one:
        mov     rcx, [rdx+rax*8]
        mov     edx, 1
        call    TerminateProcess
.out:
        xor     eax, eax
        add     rsp, 40
        ret

astra_fn___my_id:                       ; () -> the number Windows has for this program
        sub     rsp, 40
        call    GetCurrentProcessId
        add     rsp, 40
        ret

astra_fn___cpus:                        ; () -> threads that can run at the same time
        sub     rsp, 40
        mov     ecx, 0xFFFF             ; ALL_PROCESSOR_GROUPS
        call    GetActiveProcessorCount
        add     rsp, 40
        ret

astra_fn___cwd:                         ; () -> the current folder
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        mov     ecx, UC_PATH_MAX
        lea     rdx, [hs_long]
        call    GetCurrentDirectoryA
        lea     rcx, [hs_long]
        mov     edx, eax
        call    hs_make
        leave
        ret

astra_fn___chdir:                       ; (path) -> Bool
        sub     rsp, 40
        call    hs_cstr
        mov     rcx, rax
        call    SetCurrentDirectoryA
        test    eax, eax
        setne   al
        movzx   eax, al
        add     rsp, 40
        ret

astra_fn___rename:                      ; (from, to) -> Bool: replaces `to` in one step
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        call    hs_path
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        call    hs_path
        mov     rcx, [rbp-16]
        mov     rdx, rax
        mov     r8d, 3                  ; REPLACE_EXISTING, COPY_ALLOWED: also to another drive
        call    MoveFileExA
        test    eax, eax
        setne   al
        movzx   eax, al
        leave
        ret

; (path, milliseconds) -> Bool: this process alone holds the lock file, which
; goes away with it. Up to four at a time; __unlock gives back the last one.
astra_fn___lock:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-16], rdx
        call    hs_path
        mov     [rbp-8], rax
.try:
        mov     rcx, [rbp-8]
        mov     edx, 0x40000000         ; GENERIC_WRITE
        xor     r8d, r8d                ; shared with nobody
        xor     r9d, r9d                ; not inherited
        mov     qword [rsp+32], 4       ; OPEN_ALWAYS
        mov     qword [rsp+40], 0x04000080 ; DELETE_ON_CLOSE
        mov     qword [rsp+48], 0
        call    CreateFileA
        cmp     rax, -1
        jne     .held
        cmp     qword [rbp-16], 0
        jle     .no
        sub     qword [rbp-16], 50
        mov     ecx, 50
        call    Sleep
        jmp     .try
.held:
        lea     rdx, [hs_lock]
        mov     rcx, [rdx+16]
        mov     [rdx+24], rcx
        mov     rcx, [rdx+8]
        mov     [rdx+16], rcx
        mov     rcx, [rdx]
        mov     [rdx+8], rcx
        mov     [rdx], rax
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

astra_fn___unlock:
        sub     rsp, 40
        mov     rcx, [hs_lock]
        test    rcx, rcx
        jz      .done
        lea     rdx, [hs_lock]
        mov     rax, [rdx+8]
        mov     [rdx], rax
        mov     rax, [rdx+16]
        mov     [rdx+8], rax
        mov     rax, [rdx+24]
        mov     [rdx+16], rax
        mov     qword [rdx+24], 0
        call    CloseHandle
.done:
        xor     eax, eax
        add     rsp, 40
        ret

; (directory) -> the names in it, a line feed after each; a directory's name ends
; in a backslash. In the order Windows gives. "" when it cannot be read.
astra_fn___list:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 704
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     rdx, rcx
        mov     [rbp-24], rcx
        mov     ecx, HS_FMT
        call    astra_fn___sb_reset
        mov     ecx, HS_FMT
        mov     rdx, [rbp-24]
        call    astra_fn___sb_puts
        mov     ecx, HS_FMT
        mov     edx, 92
        call    astra_fn___sb_putc
        mov     ecx, HS_FMT
        mov     edx, '*'
        call    astra_fn___sb_putc
        mov     ecx, HS_FMT
        call    astra_fn___sb_str
        mov     rcx, rax
        call    hs_path
        mov     rsi, rax
        mov     ecx, HS_FMT
        call    astra_fn___sb_reset
        ; the W functions, because the A ones have room for 259 bytes of a name only
        xor     ecx, ecx
        xor     edx, edx
        mov     r8, rsi
        mov     r9d, -1
        lea     rax, [hs_wide]
        mov     [rsp+32], rax
        mov     dword [rsp+40], UC_PATH_MAX/3
        call    MultiByteToWideChar
        test    eax, eax
        jz      .end
        lea     rcx, [hs_wide]
        lea     rdx, [rbp-624]          ; WIN32_FIND_DATAW (592 bytes)
        call    FindFirstFileW
        cmp     rax, -1
        je      .end
        mov     rbx, rax
.entry:
        xor     ecx, ecx
        xor     edx, edx
        lea     r8, [rbp-624+44]        ; cFileName
        mov     r9d, -1
        lea     rsi, [hs_long]
        mov     [rsp+32], rsi
        mov     dword [rsp+40], UC_PATH_MAX
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        call    WideCharToMultiByte
        test    eax, eax
        jz      .next
        cmp     word [rsi], '.'
        je      .next
        cmp     word [rsi], '..'
        jne     .name
        cmp     byte [rsi+2], 0
        je      .next
.name:
        movzx   edx, byte [rsi]
        test    edx, edx
        jz      .ended
        mov     ecx, HS_FMT
        call    astra_fn___sb_putc
        inc     rsi
        jmp     .name
.ended:
        test    byte [rbp-624], 0x10    ; FILE_ATTRIBUTE_DIRECTORY
        jz      .file
        mov     ecx, HS_FMT
        mov     edx, 92
        call    astra_fn___sb_putc
.file:
        mov     ecx, HS_FMT
        mov     edx, 10
        call    astra_fn___sb_putc
.next:
        mov     rcx, rbx
        lea     rdx, [rbp-624]
        call    FindNextFileW
        test    eax, eax
        jnz     .entry
        mov     rcx, rbx
        call    FindClose
.end:
        mov     ecx, HS_FMT
        call    astra_fn___sb_str
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        leave
        ret

astra_fn___getenv:                      ; (name) -> its value; __ok is false without one
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        mov     qword [hs_ok], 0
        call    hs_cstr
        mov     [rbp-16], rax
        mov     rcx, rax
        xor     edx, edx
        xor     r8d, r8d
        call    GetEnvironmentVariableA
        test    eax, eax
        jz      .none
        mov     ebx, eax                ; with the NUL
        mov     ecx, eax
        call    hs_new
        mov     [rbp-24], rax
        mov     rcx, [rbp-16]
        lea     rdx, [rax+8]
        mov     r8d, ebx
        call    GetEnvironmentVariableA
        cmp     eax, ebx                ; it can have grown in between
        jae     .none
        mov     ecx, eax
        mov     rax, [rbp-24]
        mov     [rax], rcx
        mov     qword [hs_ok], 1
        jmp     .out
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        leave
        ret

astra_fn___setenv:                      ; (name, value) for the programs started from here;
        push    rbp                     ; "" removes the variable
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        call    hs_cstr
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        call    hs_cstr
        mov     rcx, [rbp-16]
        xor     edx, edx
        cmp     byte [rax], 0
        cmovne  rdx, rax
        call    SetEnvironmentVariableA
        xor     eax, eax
        leave
        ret

astra_fn___attributes:                  ; (path) -> the Windows file attributes or -1
        sub     rsp, 40
        call    hs_path
        mov     rcx, rax
        call    GetFileAttributesA
        movsxd  rax, eax
        add     rsp, 40
        ret

astra_fn___unprotect:                   ; (path) a read-only file can be deleted after this
        sub     rsp, 40
        call    hs_path
        mov     rcx, rax
        mov     edx, 0x80
        call    SetFileAttributesA
        xor     eax, eax
        add     rsp, 40
        ret

astra_fn___write_limit:                 ; (bytes) that the next __run_to may write
        mov     [hs_wlimit], rcx
        xor     eax, eax
        ret

astra_fn___ticks:                       ; () -> milliseconds since Windows started
        sub     rsp, 40
        call    GetTickCount64
        add     rsp, 40
        ret

astra_fn___sleep:                       ; (milliseconds)
        sub     rsp, 40
        call    Sleep
        add     rsp, 40
        xor     eax, eax
        ret

astra_fn___exists:                      ; (path) -> Bool
        sub     rsp, 40
        call    hs_path
        mov     rcx, rax
        call    GetFileAttributesA
        cmp     eax, -1
        setne   al
        movzx   eax, al
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
;  Used by the standard library (std/) and, __canon, by the compiler.
;  docs/STDLIB.md lists who uses what.
; ---------------------------------------------------------------------------
; (path) -> the one full path of a file; of a folder when the path ends in a backslash
astra_fn___canon:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     qword [hs_ok], 0
        mov     ebx, 0x80               ; without FILE_FLAG_BACKUP_SEMANTICS: files only
        test    rcx, rcx
        jz      .file
        mov     rax, [rcx]
        test    rax, rax
        jz      .file
        cmp     byte [rcx+rax+7], '\'
        jne     .file
        mov     ebx, 0x02000080
.file:
        call    hs_path
        mov     rcx, rax
        xor     edx, edx                ; no access needed to ask for the name
        mov     r8d, 7                  ; share everything
        xor     r9d, r9d
        mov     qword [rsp+32], 3       ; OPEN_EXISTING
        mov     [rsp+40], rbx
        mov     qword [rsp+48], 0
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     rbx, rax
        mov     rcx, rax
        lea     rdx, [hs_long]
        mov     r8d, UC_PATH_MAX
        xor     r9d, r9d
        call    GetFinalPathNameByHandleA
        mov     [rbp-16], eax
        mov     rcx, rbx
        call    CloseHandle
        mov     edx, [rbp-16]
        test    edx, edx
        jz      .fail
        cmp     edx, UC_PATH_MAX
        jae     .fail
        mov     qword [hs_ok], 1
        lea     rcx, [hs_long]
        call    hs_make
        jmp     .out
.fail:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        leave
        ret

astra_fn___fmt_float:                   ; (x) -> String, the text io.print writes
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     rax, [rt_target]
        mov     [rbp-8], rax
        mov     qword [rt_target], 3
        lea     rax, [hs_sb_len]
        mov     qword [rax+HS_FMT*8], 0
        call    astra_print_float
        mov     rax, [rbp-8]
        mov     [rt_target], rax
        mov     ecx, HS_FMT
        call    astra_fn___sb_str
        leave
        ret

; what `+` and `+=` with text on one side call (sema puts the calls in)
astra_fn___append:                      ; (b, a) -> a + b: `a += b` evaluates b first
        xchg    rcx, rdx
        jmp     astra_fn___concat

astra_fn___append_to:                   ; (b, p) -> *p = *p + b
        push    rbx
        sub     rsp, 32
        test    rdx, rdx
        jz      astra_null_deref
        mov     rbx, rdx
        mov     rdx, rcx
        mov     rcx, [rbx]
        call    astra_fn___concat
        mov     [rbx], rax
        add     rsp, 32
        pop     rbx
        ret

astra_fn___text_bool:                   ; (Bool) -> what io.print writes, also below
        test    cl, cl
        lea     rcx, [rt_true]
        mov     edx, 4
        jnz     hs_make
        lea     rcx, [rt_false]
        mov     edx, 5
        jmp     hs_make

astra_fn___text_char:                   ; (Char) -> String of one byte
        sub     rsp, 40
        mov     [rsp+32], cl
        lea     rcx, [rsp+32]
        mov     edx, 1
        call    hs_make
        add     rsp, 40
        ret

astra_fn___text_int:                    ; (Int) -> String
        sub     rsp, 72
        lea     r8, [rsp+64]            ; the digits go down from here
        mov     r9, r8
        mov     rax, rcx
        neg     rax                     ; the most negative one stays, and is right unsigned
        cmovs   rax, rcx
        mov     r10d, 10
.digit:
        xor     edx, edx
        div     r10
        add     dl, '0'
        dec     r8
        mov     [r8], dl
        test    rax, rax
        jnz     .digit
        test    rcx, rcx
        jns     .done
        dec     r8
        mov     byte [r8], '-'
.done:
        mov     rcx, r8
        mov     rdx, r9
        sub     rdx, r8
        call    hs_make
        add     rsp, 72
        ret

astra_fn___concat:                      ; (a, b) -> String
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        xor     eax, eax
        test    rcx, rcx
        jz      .a
        mov     rax, [rcx]
.a:
        test    rdx, rdx
        jz      .b
        add     rax, [rdx]
.b:
        mov     rcx, rax
        call    hs_new
        lea     r8, [rax+8]
        mov     rcx, [rbp-8]
        call    .copy
        mov     rcx, [rbp-16]
        call    .copy
        leave
        ret
.copy:                                  ; rcx = String, r8 = where; keeps rax
        test    rcx, rcx
        jz      .copied
        mov     r9, [rcx]
.next:
        test    r9, r9
        jz      .copied
        mov     dl, [rcx+8]
        mov     [r8], dl
        inc     rcx
        inc     r8
        dec     r9
        jmp     .next
.copied:
        ret

astra_fn___spaced:                      ; (a, b) -> a, a space, b: for io.println(a, b)
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     eax, 1
        test    rcx, rcx
        jz      .a
        add     rax, [rcx]
.a:
        test    rdx, rdx
        jz      .b
        add     rax, [rdx]
.b:
        mov     rcx, rax
        call    hs_new
        lea     r8, [rax+8]
        mov     rcx, [rbp-8]
        call    astra_fn___concat.copy
        mov     byte [r8], ' '
        inc     r8
        mov     rcx, [rbp-16]
        call    astra_fn___concat.copy
        leave
        ret

; one line of standard input without its line end; __ok is false at the end
; hs_fill() -> eax = bytes of standard input now in hs_in_buf, 0 at its end. A console
; gives UTF-16, whatever its own code page is.
hs_fill:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        sub     rsp, 80
        mov     dword [hs_in_pos], 0
        mov     dword [hs_in_len], 0
        mov     ecx, -10                ; STD_INPUT_HANDLE
        call    GetStdHandle
        mov     rbx, rax
        mov     rcx, rax
        lea     rdx, [rbp-24]
        call    GetConsoleMode
        test    eax, eax
        jnz     .console
        mov     rcx, rbx
        lea     rdx, [hs_in_buf]
        mov     r8d, HS_INBUF
        lea     r9, [hs_in_len]
        mov     qword [rsp+32], 0
        call    ReadFile
        test    eax, eax
        jz      .end
        mov     eax, [hs_in_len]
        jmp     .out
.console:
        mov     esi, [hs_in_half]       ; the first half of a character, from last time
        lea     rdx, [hs_in_wide]
        lea     rdx, [rdx+rsi*2]
        mov     rcx, rbx
        mov     r8d, HS_INBUF / 3 - 1   ; at most three bytes each
        lea     r9, [rbp-24]
        mov     dword [r9], 0
        mov     qword [rsp+32], 0
        call    ReadConsoleW
        test    eax, eax
        jz      .end
        mov     eax, [rbp-24]
        test    eax, eax
        jz      .end
        lea     rdx, [hs_in_wide]
        cmp     word [rdx+rsi*2], 26    ; Ctrl+Z in front of a line ends the input
        je      .end
        add     esi, eax
        mov     dword [hs_in_half], 0
        movzx   ebx, word [rdx+rsi*2-2]
        mov     eax, ebx
        and     eax, 0xFC00
        cmp     eax, 0xD800
        jne     .convert
        dec     esi
        mov     dword [hs_in_half], 1
.convert:
        test    esi, esi
        jz      .kept
        mov     ecx, 65001
        xor     edx, edx
        lea     r8, [hs_in_wide]
        mov     r9d, esi
        lea     rax, [hs_in_buf]
        mov     [rsp+32], rax
        mov     dword [rsp+40], HS_INBUF
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        call    WideCharToMultiByte
        mov     [hs_in_len], eax
.kept:
        cmp     dword [hs_in_half], 0
        je      .got
        lea     rdx, [hs_in_wide]
        mov     [rdx], bx
.got:
        mov     eax, [hs_in_len]
        test    eax, eax
        jnz     .out
        mov     ecx, -10
        call    GetStdHandle
        mov     rbx, rax
        jmp     .console                ; only half a character so far
.end:
        mov     dword [hs_in_half], 0
        xor     eax, eax
.out:
        add     rsp, 80
        pop     rsi
        pop     rbx
        pop     rbp
        ret

astra_fn___read_line:                   ; () -> String
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     qword [hs_ok], 0
        lea     rax, [hs_sb_len]
        mov     qword [rax+HS_FMT*8], 0
.next:
        mov     eax, [hs_in_pos]
        cmp     eax, [hs_in_len]
        jb      .have
        call    hs_fill
        test    eax, eax
        jz      .end                    ; a closed pipe ends the input too
        jmp     .next
.have:
        inc     dword [hs_in_pos]
        mov     qword [hs_ok], 1
        lea     rcx, [hs_in_buf]
        movzx   ebx, byte [rcx+rax]
        cmp     bl, 10
        je      .end
        mov     ecx, HS_FMT
        mov     edx, ebx
        call    astra_fn___sb_putc
        jmp     .next
.end:
        lea     rax, [hs_sb_len]        ; CR LF is one line end
        mov     rdx, [rax+HS_FMT*8]
        test    rdx, rdx
        jz      .make
        cmp     bl, 10
        jne     .make
        lea     rcx, [hs_sb_ptr]
        mov     rcx, [rcx+HS_FMT*8]
        cmp     byte [rcx+rdx-1], 13
        jne     .make
        dec     qword [rax+HS_FMT*8]
.make:
        mov     ecx, HS_FMT
        call    astra_fn___sb_str
        mov     rbx, [rbp-8]
        leave
        ret

; ---- open files. A program holds a number, never a Win32 handle. The number is
; count * HS_NFILE + table entry and is given out once, so a wrong or closed one
; is an error and nothing else, also when the entry is in use again.
astra_fn___open:                        ; (path, 0 read | 1 replace | 2 append) -> number or -1
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], rdx
        mov     [rbp-24], rcx
        mov     qword [hs_ok], 0
        xor     ebx, ebx
        lea     rax, [hs_files]
.slot:
        cmp     ebx, HS_NFILE
        jae     .fail
        cmp     qword [rax+rbx*8], 0
        je      .free
        inc     ebx
        jmp     .slot
.free:
        cmp     qword [rbp-16], 2
        ja      .fail
        mov     rcx, [rbp-24]
        call    hs_path
        mov     rcx, rax
        mov     edx, 0x80000000         ; GENERIC_READ, OPEN_EXISTING, share read
        mov     r8d, 1
        mov     eax, 3
        cmp     qword [rbp-16], 0
        je      .go
        mov     edx, 0x40000000         ; GENERIC_WRITE, CREATE_ALWAYS
        mov     eax, 2
        cmp     qword [rbp-16], 1
        je      .go
        mov     eax, 4                  ; OPEN_ALWAYS
.go:
        xor     r9d, r9d
        mov     [rsp+32], rax
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        lea     rcx, [hs_files]
        mov     [rcx+rbx*8], rax
        mov     rdx, [hs_file_last]
        add     rdx, HS_NFILE
        mov     [hs_file_last], rdx
        lea     rcx, [hs_file_no]
        lea     rcx, [rcx+rbx*8]
        add     rbx, rdx
        mov     [rcx], rbx
        cmp     qword [rbp-16], 2
        jne     .ok
        mov     rcx, rax
        xor     edx, edx
        xor     r8d, r8d
        mov     r9d, 2                  ; FILE_END
        call    SetFilePointer
.ok:
        mov     qword [hs_ok], 1
        mov     rax, rbx
        jmp     .out
.fail:
        mov     rax, -1
.out:
        mov     rbx, [rbp-8]
        leave
        ret

; hs_file(rcx = number) -> rax = handle or 0, rdx = table entry; __ok is false
hs_file:
        xor     eax, eax
        mov     [hs_ok], rax
        mov     edx, ecx
        and     edx, HS_NFILE-1
        lea     r8, [hs_file_no]
        cmp     [r8+rdx*8], rcx
        jne     .r
        lea     r8, [hs_files]
        mov     rax, [r8+rdx*8]
.r:
        ret

astra_fn___fread:                       ; (number, at most n bytes) -> String, "" at the end
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     rsi, rdx
        call    hs_file
        test    rax, rax
        jz      .fail
        mov     rbx, rax
        cmp     rsi, 0x4000000          ; 64 MiB; a negative count is above it too
        ja      .fail
        mov     rcx, rsi
        call    hs_new
        mov     rcx, rbx
        mov     rbx, rax
        lea     rdx, [rax+8]
        mov     r8, rsi
        lea     r9, [rbp-24]
        mov     qword [rbp-24], 0
        mov     qword [rsp+32], 0
        call    ReadFile
        test    eax, eax
        jz      .fail
        mov     qword [hs_ok], 1
        mov     eax, [rbp-24]
        mov     [rbx], rax
        mov     rax, rbx
        jmp     .out
.fail:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        leave
        ret

astra_fn___fwrite:                      ; (number, s) -> Bool: all of it was written
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rdx
        call    hs_file
        test    rax, rax
        jz      .no
        mov     rcx, rax
        mov     rdx, [rbp-8]
        test    rdx, rdx
        jz      .yes
        mov     r8, [rdx]
        test    r8, r8
        jz      .yes
        mov     [rbp-16], r8
        add     rdx, 8
        lea     r9, [rbp-24]
        mov     qword [rbp-24], 0
        mov     qword [rsp+32], 0
        call    WriteFile
        test    eax, eax
        jz      .no
        mov     eax, [rbp-24]
        cmp     rax, [rbp-16]
        jne     .no
.yes:
        mov     qword [hs_ok], 1
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

astra_fn___close:                       ; (number) -> Bool: it was open
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    hs_file
        test    rax, rax
        jz      .out
        lea     rcx, [hs_files]
        mov     qword [rcx+rdx*8], 0
        mov     rcx, rax
        call    CloseHandle
        mov     qword [hs_ok], 1
        mov     eax, 1
.out:
        leave
        ret

astra_fn___is_dir:                      ; (path) -> Bool
        sub     rsp, 40
        call    hs_path
        mov     rcx, rax
        call    GetFileAttributesA
        xor     ecx, ecx
        cmp     eax, -1
        cmove   eax, ecx
        shr     eax, 4                  ; FILE_ATTRIBUTE_DIRECTORY
        and     eax, 1
        add     rsp, 40
        ret

astra_fn___rmdir:                       ; (path) -> Bool: an empty directory was removed
        sub     rsp, 40
        call    hs_path
        mov     rcx, rax
        call    RemoveDirectoryA
        test    eax, eax
        setne   al
        movzx   eax, al
        add     rsp, 40
        ret

astra_fn___trunc:                       ; (Float) -> Int toward zero; min when it does not fit
        cvttsd2si rax, xmm0
        ret

astra_fn___sqrt:                        ; (Float) -> Float
        sqrtsd  xmm0, xmm0
        ret

astra_fn___chr:                         ; (Int) -> Char, the low byte
astra_fn___ord:                         ; (Char) -> Int
        movzx   eax, cl
        ret

; blocks of 8-byte elements, for std.memory. `delete` frees them.
astra_fn___mem_new:                     ; (elements) -> Ptr[Int], zeroed
astra_fn___mem_new_s:                   ; (elements) -> Ptr[String]
        mov     rax, HEAP_CAP/8
        cmp     rcx, rax
        jbe     .fits
        mov     rcx, rax                ; too many, or negative: out of memory
        inc     rcx
.fits:
        shl     rcx, 3
        jmp     astra_halloc

astra_fn___mem_at:                      ; (Ptr[Int], i) -> address of element i, unchecked
astra_fn___mem_at_s:                    ; (Ptr[String], i)
        lea     rax, [rcx+rdx*8]
        ret
