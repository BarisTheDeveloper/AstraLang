; ============================================================================
;  compiler/mem.asm -- arena allocator, growable text buffers, OS layer
; ============================================================================

default rel
bits 64
%include "astra.inc"

; argv[0] plus at most 64 arguments
%define ARG_SLOTS 65

extern VirtualAlloc
extern ExitProcess
extern diag_write
extern uc_winpath
extern CreateFileA
extern ReadFile
extern WriteFile
extern CloseHandle
extern GetFileSizeEx
extern CreateProcessA
extern WaitForSingleObject
extern GetExitCodeProcess
extern GetModuleFileNameA
extern GetCommandLineW
extern GetACP
extern WideCharToMultiByte
extern CreateDirectoryA
extern GetFileAttributesA
extern DeleteFileA
extern Sleep
extern GetLastError

global arena_base
global arena_used
global arena_cap
global arena_init
global arena_alloc

global sb_ptr
global sb_len
global sb_cap
global b2_ptr
global b2_len
global b2_cap
global sb_init
global sb_reset
global sb_putc
global sb_puts
global sb_cstr
global sb_i64
global sb_space
global sb_hex
global b2_init
global b2_reset
global b2_putc
global b2_puts
global b2_cstr
global b2_i64
global b2_space
global buff_putc
global buff_puts
global buff_cstr
global buff_i64
global buff_space
global buff_hex
global buff_grow

global sys_read_file
global sys_write_file
global sys_mkdir
global sys_run
global sys_self_dir
global sys_args
global sys_argc
global sys_argv
global sys_argv_len
global sys_file_exists
global sys_delete
global sys_remove_wait
global sys_lock
global mem_eq

section .data
align 8
arena_base:     dq 0
arena_used:     dq 0
arena_cap:      dq 0

sb_ptr:         dq 0
sb_len:         dq 0
sb_cap:         dq 0
b2_ptr:         dq 0
b2_len:         dq 0
b2_cap:         dq 0

sys_argc:       dq 0
global sys_program
sys_program:    dq 0                      ; for one sys_run: a program whose path is too long
                                          ; for the command line
sys_argv:       dq 0
sys_argv_len:   dq 0

section .bss
sys_dirbuf:     resb 1024
sys_runbuf:     resb 8192
arg_ptrs:       resq ARG_SLOTS
arg_lens:       resq ARG_SLOTS

section .data
msg_arena_limit: db "error[E0203]: compiler limit exceeded: program is too large for the compiler's 128 MB working memory", 10, "error: could not compile due to 1 previous error", 10
MSG_ARENA_LIMIT_LEN equ $ - msg_arena_limit
msg_cmd_long:    db "error: toolchain command line too long (max 8190 bytes)", 10
MSG_CMD_LONG_LEN equ $ - msg_cmd_long

section .text

; ---------------------------------------------------------------------------
; arena_init(rcx = bytes) -> eax = 1/0
; ---------------------------------------------------------------------------
arena_init:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        xor     ecx, ecx
        mov     rdx, [rbp-8]
        mov     r8d, 0x3000               ; MEM_COMMIT | MEM_RESERVE
        mov     r9d, 4                    ; PAGE_READWRITE
        call    VirtualAlloc
        test    rax, rax
        jz      .fail
        mov     [arena_base], rax
        mov     qword [arena_used], 0
        mov     rcx, [rbp-8]
        mov     [arena_cap], rcx
        mov     eax, 1
        leave
        ret
.fail:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; arena_alloc(rcx = bytes) -> rax = zeroed 16-byte aligned block, or 0
; ---------------------------------------------------------------------------
arena_alloc:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx              ; requested
        mov     rax, [arena_used]
        add     rax, 15
        and     rax, -16
        mov     [rbp-16], rax             ; aligned offset
        mov     rdx, rax
        add     rdx, [rbp-8]
        jc      .oom                      ; request so large the sum wraps
        add     rdx, 16
        jc      .oom
        cmp     rdx, [arena_cap]
        ja      .oom
        mov     [arena_used], rdx
        mov     rax, [rbp-16]
        add     rax, [arena_base]
        mov     [rbp-24], rax
        ; zero the requested range
        mov     rdi, rax
        mov     rcx, [rbp-8]
        add     rcx, 8
        xor     eax, eax
        rep     stosb
        mov     rax, [rbp-24]
        leave
        ret
.oom:
        ; exhaustion is a clean diagnostic, never a null result for callers.
        ; Callers (sb_/b2_ grow, codegen) reach here with either stack parity, so
        ; re-align before the Win32 calls (ExitProcess faults on a misaligned rsp).
        and     rsp, -16
        sub     rsp, 32
        lea     rcx, [rel msg_arena_limit]
        mov     edx, MSG_ARENA_LIMIT_LEN
        call    diag_write
        mov     ecx, 1
        call    ExitProcess

; ---------------------------------------------------------------------------
; buff_grow(rcx = buf, rdx = needed capacity) -> eax = 1/0
; ---------------------------------------------------------------------------
buff_grow:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, [rcx+16]
        test    rax, rax
        jnz     .loop
        mov     rax, 4096
.loop:
        cmp     rax, [rbp-16]
        jae     .alloc
        add     rax, rax
        jmp     .loop
.alloc:
        mov     [rbp-24], rax
        mov     rcx, rax
        call    arena_alloc
        test    rax, rax
        jz      .oom
        mov     [rbp-32], rax
        mov     rcx, [rbp-8]
        mov     rsi, [rcx]
        mov     rdi, rax
        mov     rcx, [rcx+8]
        rep     movsb
        mov     rcx, [rbp-8]
        mov     rax, [rbp-32]
        mov     [rcx], rax
        mov     rax, [rbp-24]
        mov     [rcx+16], rax
        mov     eax, 1
        leave
        ret
.oom:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; buff_putc(rcx = buf, edx = byte)
; ---------------------------------------------------------------------------
buff_putc:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, [rcx+8]
        add     rax, 2
        cmp     rax, [rcx+16]
        jbe     .have
        mov     rdx, rax
        call    buff_grow
        mov     rcx, [rbp-8]
.have:
        mov     rax, [rcx+8]
        mov     rdx, [rcx]
        mov     r8, [rbp-16]
        mov     [rdx+rax], r8b
        inc     rax
        mov     [rcx+8], rax
        mov     byte [rdx+rax], 0
        leave
        ret

; ---------------------------------------------------------------------------
; buff_puts(rcx = buf, rdx = ptr, r8 = len)
; ---------------------------------------------------------------------------
buff_puts:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        mov     rax, [rcx+8]
        add     rax, r8
        add     rax, 2
        cmp     rax, [rcx+16]
        jbe     .have
        mov     rdx, rax
        call    buff_grow
        mov     rcx, [rbp-8]
.have:
        mov     rdx, [rcx]
        add     rdx, [rcx+8]
        mov     rsi, [rbp-16]
        mov     rdi, rdx
        mov     rcx, [rbp-24]
        rep     movsb
        mov     rcx, [rbp-8]
        mov     rax, [rcx+8]
        add     rax, [rbp-24]
        mov     [rcx+8], rax
        mov     rdx, [rcx]
        mov     byte [rdx+rax], 0
        leave
        ret

; ---------------------------------------------------------------------------
; buff_cstr(rcx = buf, rdx = NUL-terminated string)
; ---------------------------------------------------------------------------
buff_cstr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, rdx
.len:
        cmp     byte [rax], 0
        je      .done
        inc     rax
        jmp     .len
.done:
        sub     rax, [rbp-16]
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        mov     r8, rax
        call    buff_puts
        leave
        ret

; ---------------------------------------------------------------------------
; buff_i64(rcx = buf, rdx = signed value)
; ---------------------------------------------------------------------------
buff_i64:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, rdx
        test    rax, rax
        jns     .pos
        mov     rcx, [rbp-8]
        mov     edx, '-'
        call    buff_putc
        mov     rax, [rbp-16]
        neg     rax
.pos:
        lea     rdi, [rbp-64+31]
        mov     rcx, 10
.digits:
        xor     edx, edx
        div     rcx
        add     dl, '0'
        dec     rdi
        mov     [rdi], dl
        test    rax, rax
        jnz     .digits
        lea     rdx, [rbp-64+31]
        sub     rdx, rdi
        mov     rcx, [rbp-8]
        mov     r8, rdx
        mov     rdx, rdi
        call    buff_puts
        leave
        ret

; ---------------------------------------------------------------------------
; buff_space(rcx = buf, rdx = count)
; ---------------------------------------------------------------------------
buff_space:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
.loop:
        cmp     qword [rbp-16], 0
        jle     .done
        mov     rcx, [rbp-8]
        mov     edx, ' '
        call    buff_putc
        dec     qword [rbp-16]
        jmp     .loop
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; buff_hex(rcx = buf, edx = 32-bit value) -- 8 lowercase hex digits
; ---------------------------------------------------------------------------
buff_hex:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        lea     rdi, [rbp-32+8]
        mov     eax, edx
        mov     ecx, 8
.hl:
        mov     edx, eax
        and     edx, 15
        cmp     edx, 10
        jb      .digit
        add     edx, 'a'-10
        jmp     .store
.digit:
        add     edx, '0'
.store:
        dec     rdi
        mov     [rdi], dl
        shr     eax, 4
        dec     ecx
        jnz     .hl
        mov     rcx, [rbp-8]
        mov     rdx, rdi
        mov     r8d, 8
        call    buff_puts
        leave
        ret

; ---------------------------------------------------------------------------
; wrappers
; ---------------------------------------------------------------------------
sb_init:
        sub     rsp, 40
        lea     rcx, [rel sb_ptr]
        mov     rdx, 8192
        call    buff_grow
        add     rsp, 40
        ret

sb_reset:
        mov     qword [sb_len], 0
        mov     rax, [sb_ptr]
        test    rax, rax
        jz      .done
        mov     byte [rax], 0
.done:
        ret

b2_init:
        sub     rsp, 40
        lea     rcx, [rel b2_ptr]
        mov     rdx, 8192
        call    buff_grow
        add     rsp, 40
        ret

b2_reset:
        mov     qword [b2_len], 0
        mov     rax, [b2_ptr]
        test    rax, rax
        jz      .done
        mov     byte [rax], 0
.done:
        ret

sb_putc:
        mov     edx, ecx
        lea     rcx, [rel sb_ptr]
        jmp     buff_putc

sb_puts:
        mov     r8, rdx
        mov     rdx, rcx
        lea     rcx, [rel sb_ptr]
        jmp     buff_puts

sb_cstr:
        mov     rdx, rcx
        lea     rcx, [rel sb_ptr]
        jmp     buff_cstr

sb_i64:
        mov     rdx, rcx
        lea     rcx, [rel sb_ptr]
        jmp     buff_i64

sb_space:
        mov     rdx, rcx
        lea     rcx, [rel sb_ptr]
        jmp     buff_space

sb_hex:
        mov     edx, ecx
        lea     rcx, [rel sb_ptr]
        jmp     buff_hex

b2_putc:
        mov     edx, ecx
        lea     rcx, [rel b2_ptr]
        jmp     buff_putc

b2_puts:
        mov     r8, rdx
        mov     rdx, rcx
        lea     rcx, [rel b2_ptr]
        jmp     buff_puts

b2_cstr:
        mov     rdx, rcx
        lea     rcx, [rel b2_ptr]
        jmp     buff_cstr

b2_i64:
        mov     rdx, rcx
        lea     rcx, [rel b2_ptr]
        jmp     buff_i64

b2_space:
        mov     rdx, rcx
        lea     rcx, [rel b2_ptr]
        jmp     buff_space

; ---------------------------------------------------------------------------
; mem_eq(rcx = a, rdx = b, r8 = len) -> eax = 1/0
; ---------------------------------------------------------------------------
mem_eq:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        test    r8, r8
        jz      .yes
.loop:
        mov     al, [rcx]
        cmp     al, [rdx]
        jne     .no
        inc     rcx
        inc     rdx
        dec     r8
        jnz     .loop
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sys_read_file(rcx = path) -> rax = bytes (NUL terminated), rdx = length
; ---------------------------------------------------------------------------
sys_read_file:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 144
        mov     [rbp-8], rcx
        mov     rcx, [rbp-8]
        mov     edx, 0x80000000           ; GENERIC_READ
        mov     r8d, 1                    ; FILE_SHARE_READ
        xor     r9d, r9d
        mov     qword [rsp+32], 3         ; OPEN_EXISTING
        mov     qword [rsp+40], 0
        mov     qword [rsp+48], 0
        call    uc_winpath
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     [rbp-16], rax
        mov     rcx, rax
        lea     rdx, [rbp-32]
        call    GetFileSizeEx
        test    eax, eax
        jz      .close_fail
        mov     rcx, [rbp-32]
        add     rcx, 16
        call    arena_alloc
        test    rax, rax
        jz      .close_fail
        mov     [rbp-40], rax
        mov     rcx, [rbp-16]
        mov     rdx, rax
        mov     r8, [rbp-32]
        lea     r9, [rbp-48]
        mov     qword [rsp+32], 0
        call    ReadFile
        test    eax, eax
        jz      .close_fail
        mov     rcx, [rbp-16]
        call    CloseHandle
        mov     rax, [rbp-40]
        mov     rdx, [rbp-32]
        mov     byte [rax+rdx], 0
        leave
        ret
.close_fail:
        mov     rcx, [rbp-16]
        call    CloseHandle
.fail:
        xor     eax, eax
        xor     edx, edx
        leave
        ret

; ---------------------------------------------------------------------------
; sys_write_file(rcx = path, rdx = data, r8 = len) -> eax = 1/0
; ---------------------------------------------------------------------------
sys_write_file:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        mov     edx, 0x40000000           ; GENERIC_WRITE
        mov     r8d, 0
        xor     r9d, r9d
        mov     qword [rsp+32], 2         ; CREATE_ALWAYS
        mov     qword [rsp+40], 0x80      ; FILE_ATTRIBUTE_NORMAL
        mov     qword [rsp+48], 0
        mov     rcx, [rbp-8]
        call    uc_winpath
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     [rbp-32], rax
        mov     rcx, rax
        mov     rdx, [rbp-16]
        mov     r8, [rbp-24]
        lea     r9, [rbp-40]
        mov     qword [rsp+32], 0
        call    WriteFile
        mov     [rbp-48], eax
        mov     rcx, [rbp-32]
        call    CloseHandle
        mov     eax, [rbp-48]
        leave
        ret
.fail:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sys_file_exists(rcx = path) -> eax = 1/0
; ---------------------------------------------------------------------------
sys_file_exists:
        sub     rsp, 40
        call    uc_winpath
        call    GetFileAttributesA
        add     rsp, 40
        cmp     eax, -1
        je      .no
        mov     eax, 1
        ret
.no:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; sys_delete(rcx = path) -> eax = 1 when the file is gone (deleted, or absent)
; ---------------------------------------------------------------------------
sys_delete:
        sub     rsp, 40
        call    uc_winpath
        call    DeleteFileA
        test    eax, eax
        jnz     .gone
        call    GetLastError
        cmp     eax, 2                    ; ERROR_FILE_NOT_FOUND
        je      .gone
        cmp     eax, 3                    ; ERROR_PATH_NOT_FOUND
        je      .gone
        xor     eax, eax
        add     rsp, 40
        ret
.gone:
        mov     eax, 1
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; sys_lock(rcx = path) -> rax = a handle to an exclusively held lock file, 0
;   when its directory does not exist (nothing to guard), -1 when it stayed
;   held by another process for about a minute.  The file goes away with the
;   handle, so a process that dies leaves no lock behind.
; ---------------------------------------------------------------------------
sys_lock:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     dword [rbp-16], 1200      ; tries, 50 ms apart
.try:
        mov     rcx, [rbp-8]
        mov     edx, 0x40000000           ; GENERIC_WRITE
        xor     r8d, r8d                  ; shared with nobody
        xor     r9d, r9d                  ; not inherited by nasm or link
        mov     qword [rsp+32], 4         ; OPEN_ALWAYS
        mov     qword [rsp+40], 0x04000080 ; DELETE_ON_CLOSE | NORMAL
        mov     qword [rsp+48], 0
        call    uc_winpath
        call    CreateFileA
        cmp     rax, -1
        jne     .done
        call    GetLastError              ; held reads as sharing violation or,
        cmp     eax, 3                    ; while it is being deleted, as denied
        je      .nodir
        dec     dword [rbp-16]
        jz      .busy
        mov     ecx, 50
        call    Sleep
        jmp     .try
.nodir:
        xor     eax, eax
.done:
        leave
        ret
.busy:
        mov     rax, -1
        leave
        ret

; ---------------------------------------------------------------------------
; sys_remove_wait(rcx = path) -> eax = 1 when no file of that name is left
; A file that just ran may still be held by another process (a virus scanner,
; for one): the delete then fails, or succeeds and leaves the name "delete
; pending" until the holder closes it. Either way a new file cannot be created
; yet, so wait until the name is really free: 100 tries, 50 ms apart.
; ---------------------------------------------------------------------------
sys_remove_wait:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     dword [rbp-16], 100
.try:
        mov     rcx, [rbp-8]
        call    uc_winpath
        call    DeleteFileA               ; the check below is what decides
        mov     rcx, [rbp-8]
        call    uc_winpath
        call    GetFileAttributesA
        cmp     eax, -1
        jne     .wait
        call    GetLastError
        cmp     eax, 2                    ; ERROR_FILE_NOT_FOUND
        je      .gone
        cmp     eax, 3                    ; ERROR_PATH_NOT_FOUND
        je      .gone
.wait:                                    ; delete pending reads as "access denied"
        dec     dword [rbp-16]
        jz      .busy
        mov     ecx, 50
        call    Sleep
        jmp     .try
.gone:
        mov     eax, 1
        leave
        ret
.busy:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sys_mkdir(rcx = path) -> eax = 1 when the directory exists afterwards
; ---------------------------------------------------------------------------
sys_mkdir:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        xor     edx, edx                  ; lpSecurityAttributes = NULL
        call    uc_winpath
        call    CreateDirectoryA
        test    eax, eax
        jnz     .ok
        call    GetLastError
        cmp     eax, 183                  ; ERROR_ALREADY_EXISTS: a file counts too
        jne     .fail
        mov     rcx, [rbp-8]
        call    uc_winpath
        call    GetFileAttributesA
        cmp     eax, -1
        je      .fail
        test    eax, 0x10                 ; FILE_ATTRIBUTE_DIRECTORY
        jz      .fail
.ok:
        mov     eax, 1
        leave
        ret
.fail:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; sys_run(rcx = NUL-terminated command) -> eax = child exit code
; Runs through cmd.exe /c so quoting behaves like a normal Windows shell.
; ---------------------------------------------------------------------------
sys_run:
        push    rbp
        mov     rbp, rsp
        ; frame (rbp-relative; rsp = rbp-304, 16-aligned):
        ;   -8    command pointer
        ;   -120  STARTUPINFOA, 104 bytes (-120 .. -17)
        ;   -152  PROCESS_INFORMATION, 24 bytes (-152 .. -129)
        ;   -160  child exit code
        ;   rsp+0 .. rsp+79 (rbp-304 .. rbp-225): shadow space and stack
        ;         arguments, which belong to the callee and overlap nothing
        sub     rsp, 304
        mov     [rbp-8], rcx
        ; build "cmd.exe /c " + cmd into sys_runbuf
        lea     rdi, [rel sys_runbuf]
        lea     rsi, [rel cmd_prefix]
        mov     rcx, 0
        rep     movsb
        mov     rsi, [rbp-8]
        ; 8190 command bytes + NUL fit: the limit msg_cmd_long states
        lea     r8, [rel sys_runbuf + 8191]   ; sys_runbuf is 8192 bytes
.cp:
        cmp     rdi, r8
        jae     .too_long                 ; never overrun, never run a cut command
        mov     al, [rsi]
        mov     [rdi], al
        test    al, al
        jz      .cp_done
        inc     rsi
        inc     rdi
        jmp     .cp
.too_long:
        lea     rcx, [rel msg_cmd_long]
        mov     edx, MSG_CMD_LONG_LEN
        call    diag_write
        mov     eax, 1
        leave
        ret
.cp_done:
        ; zero STARTUPINFOA (104 bytes) at rbp-120
        lea     rdi, [rbp-120]
        xor     eax, eax
        mov     rcx, 104
        rep     stosb
        mov     dword [rbp-120], 104      ; cb
        ; CreateProcessA(NULL, cmdline, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)
        xor     ecx, ecx
        xchg    rcx, [rel sys_program]
        lea     rdx, [rel sys_runbuf]
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+32], 1         ; bInheritHandles = TRUE
        mov     qword [rsp+40], 0         ; dwCreationFlags
        mov     qword [rsp+48], 0         ; lpEnvironment
        mov     qword [rsp+56], 0         ; lpCurrentDirectory
        lea     rax, [rbp-120]
        mov     [rsp+64], rax             ; lpStartupInfo
        lea     rax, [rbp-152]
        mov     [rsp+72], rax             ; lpProcessInformation
        call    CreateProcessA
        test    eax, eax
        jz      .spawn_fail
        mov     rcx, [rbp-152]            ; hProcess
        mov     edx, -1                   ; INFINITE
        call    WaitForSingleObject
        mov     rcx, [rbp-152]
        lea     rdx, [rbp-160]
        call    GetExitCodeProcess
        mov     rcx, [rbp-152]
        call    CloseHandle
        mov     rcx, [rbp-144]            ; hThread
        call    CloseHandle
        mov     eax, [rbp-160]
        leave
        ret
.spawn_fail:
        mov     eax, -1
        leave
        ret

section .rdata
cmd_prefix: db ""
section .text

; ---------------------------------------------------------------------------
; sys_self_dir() -> rax = directory of this executable (trailing backslash)
; ---------------------------------------------------------------------------
sys_self_dir:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        xor     ecx, ecx
        lea     rdx, [rel sys_dirbuf]
        mov     r8d, 1000
        call    GetModuleFileNameA
        lea     rsi, [rel sys_dirbuf]
        mov     rcx, rax
        mov     rdi, rsi
.find:
        cmp     rcx, 0
        je      .none
        cmp     byte [rdi+rcx], '\'
        je      .found
        cmp     byte [rdi+rcx], '/'
        je      .found
        dec     rcx
        jmp     .find
.found:
        mov     byte [rdi+rcx+1], 0
.none:
        mov     rax, rsi
        leave
        ret

; ---------------------------------------------------------------------------
; sys_args() -> rax = argc; -1 when there are too many arguments, -2 when one
; cannot be represented in the ANSI code page
;
; The wide command line is converted here, without best-fit mapping: the A
; entry points would silently turn a name into a look-alike and so operate on a
; different file. Quotes may cover any part of an argument; they group and are
; removed (no backslash escapes: a Windows path cannot contain a quote).
; argv[0] is never used and is left empty, so an install path outside the code
; page does not matter here.
; ---------------------------------------------------------------------------
sys_args:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        call    GetCommandLineW
        ; skip the program name: a quoted run, or up to the first blank
        cmp     word [rax], '"'
        jne     .prog
        add     rax, 2
.prog_q:
        cmp     word [rax], 0
        je      .skipped
        add     rax, 2
        cmp     word [rax-2], '"'
        jne     .prog_q
        jmp     .skipped
.prog:
        cmp     word [rax], 0
        je      .skipped
        cmp     word [rax], ' '
        je      .skipped
        cmp     word [rax], 9
        je      .skipped
        add     rax, 2
        jmp     .prog
.skipped:
        mov     [rbp-16], rax             ; wide text after argv[0]

        call    GetACP
        mov     [rbp-24], eax
        mov     dword [rbp-32], 0x400     ; WC_NO_BEST_FIT_CHARS
        lea     rax, [rbp-40]
        mov     [rbp-48], rax             ; lpUsedDefaultChar
        mov     dword [rbp-40], 0
        cmp     dword [rbp-24], 65001     ; a UTF-8 code page holds every name,
        jne     .size                     ; and rejects both of the above
        mov     dword [rbp-32], 0x80      ; WC_ERR_INVALID_CHARS
        mov     qword [rbp-48], 0
.size:
        mov     qword [rbp-56], 0         ; output buffer: size query first
        mov     qword [rbp-64], 0
        call    .convert
        test    eax, eax
        jz      .unmappable
        mov     [rbp-64], rax
        mov     rcx, rax
        call    arena_alloc
        mov     [rbp-56], rax
        call    .convert
        test    eax, eax
        jz      .unmappable
        cmp     dword [rbp-40], 0
        jne     .unmappable

        ; split in place: rsi reads, rdi writes (never ahead of rsi)
        lea     rcx, [rel arg_ptrs]
        mov     rax, [rbp-56]
        mov     [rcx], rax
        lea     rcx, [rel arg_lens]
        mov     qword [rcx], 0
        mov     rbx, 1                    ; argc
        mov     rsi, rax
.next:
        mov     al, [rsi]
        cmp     al, ' '
        je      .ws
        cmp     al, 9
        je      .ws
        test    al, al
        jz      .done
        cmp     rbx, ARG_SLOTS            ; a further argument: reject, never drop
        jae     .too_many
        mov     rdi, rsi
        mov     [rbp-72], rsi             ; argument start
        xor     edx, edx                  ; inside quotes
.ch:
        mov     al, [rsi]
        test    al, al
        jz      .end
        cmp     al, '"'
        jne     .not_quote
        xor     edx, 1
        inc     rsi
        jmp     .ch
.not_quote:
        test    edx, edx
        jnz     .take
        cmp     al, ' '
        je      .end
        cmp     al, 9
        je      .end
.take:
        mov     [rdi], al
        inc     rdi
        inc     rsi
        jmp     .ch
.end:
        mov     rax, [rbp-72]
        lea     rcx, [rel arg_ptrs]
        mov     [rcx+rbx*8], rax
        mov     rdx, rdi
        sub     rdx, rax
        lea     rcx, [rel arg_lens]
        mov     [rcx+rbx*8], rdx
        inc     rbx
        jmp     .next
.ws:
        inc     rsi
        jmp     .next
.done:
        mov     [rel sys_argc], rbx
        lea     rax, [rel arg_ptrs]
        mov     [rel sys_argv], rax
        lea     rax, [rel arg_lens]
        mov     [rel sys_argv_len], rax
        mov     rax, rbx
        jmp     .out
.too_many:
        mov     rax, -1
        jmp     .out
.unmappable:
        mov     rax, -2
.out:
        mov     rbx, [rbp-8]
        leave
        ret

; WideCharToMultiByte over [rbp-16] into [rbp-56], [rbp-64] bytes (NUL included)
.convert:
        sub     rsp, 72                   ; 4 stack arguments + shadow, aligned
        mov     ecx, [rbp-24]
        mov     edx, [rbp-32]
        mov     r8, [rbp-16]
        mov     r9d, -1                   ; NUL-terminated input
        mov     rax, [rbp-56]
        mov     [rsp+32], rax
        mov     rax, [rbp-64]
        mov     [rsp+40], rax
        mov     qword [rsp+48], 0         ; lpDefaultChar
        mov     rax, [rbp-48]
        mov     [rsp+56], rax
        call    WideCharToMultiByte
        add     rsp, 72
        ret
