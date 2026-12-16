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
global astra_bounds_fail

extern GetStdHandle
extern WriteFile
extern ExitProcess
extern GetProcessHeap
extern HeapAlloc
extern HeapFree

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
rt_bounds:    db "astra: index out of bounds", 10, 0

align 8
c_ten:        dq 10.0
c_one:        dq 1.0
c_1e15:       dq 1.0e15
c_1e_minus4:  dq 1.0e-4
c_round6:     dq 0.0000005

section .bss
rt_stdout:    resq 1
rt_stderr:    resq 1
rt_target:    resq 1                    ; 1 = stdout, 2 = stderr
rt_itoa_buf:  resb 32

section .text

; ---------------------------------------------------------------------------
; astra_rt_init -- cache the stdout handle.
; ---------------------------------------------------------------------------
astra_rt_init:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     rcx, -11                  ; STD_OUTPUT_HANDLE
        call    GetStdHandle
        mov     [rt_stdout], rax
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
        mov     rbp, rsp
        and     rsp, -16
        sub     rsp, 32
        call    astra_rt_init
        call    astra_main
        mov     ecx, eax
        call    ExitProcess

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
        je      .to_err
        cmp     qword [rt_stdout], 0
        jne     .use_out
        mov     rcx, -11
        call    GetStdHandle
        mov     [rt_stdout], rax
.use_out:
        mov     rax, [rt_stdout]
        jmp     .have
.to_err:
        cmp     qword [rt_stderr], 0
        jne     .use_err
        mov     rcx, -12
        call    GetStdHandle
        mov     [rt_stderr], rax
.use_err:
        mov     rax, [rt_stderr]
.have:
        mov     rcx, rax
        mov     rdx, [rbp-8]
        mov     r8,  [rbp-16]
        lea     r9,  [rbp-24]
        mov     qword [rsp+32], 0
        call    WriteFile
.done:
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
        call    .fixed
        lea     rcx, [rel rt_e]
        mov     rdx, 1
        call    astra_print_str
        test    ebx, ebx
        js      .sci_neg
        lea     rcx, [rel rt_plus]
        mov     rdx, 1
        call    astra_print_str
        jmp     .sci_exp
.sci_neg:
        mov     eax, ebx
        neg     eax
        mov     ebx, eax
.sci_exp:
        movsxd  rcx, ebx
        call    astra_print_int
        jmp     .done

; ---- internal: print xmm0 (non-negative) in fixed notation ---------------
.fixed:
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
        ret
.fixed_dotzero:
        lea     rcx, [rel rt_zero_dot]
        mov     rdx, 2
        call    astra_print_str
.fixed_ret:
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
        call    ExitProcess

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
        call    ExitProcess
