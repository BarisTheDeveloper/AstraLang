# Platform Support

## Supported today

| Property | Value |
|----------|-------|
| Host | Windows x86-64 (Windows 10/11) |
| Target | Windows x86-64, PE/COFF, console subsystem |
| Object format | COFF via `nasm -f win64` |
| Linker | MSVC `link.exe` (Visual Studio 2022/2026 toolchain) |
| Import libraries | `kernel32.lib` only (runtime is freestanding) |
| Calling convention | Microsoft x64 |
| Output | `build/<name>.exe`, no CRT dependency, no CRT startup |

The compiler binary itself (`build/astra.exe`) is also NASM-written and links
against `kernel32` alone.

## Not supported

* **ARM64** — no code generator exists. It is not partially supported, not
  "experimental": there is simply no backend. The compiler prints nothing
  about ARM64 because it cannot target it.
* **Linux / macOS** — the runtime, ABI and object format are Windows-specific.
  A port would need a new runtime, a new calling-convention mapping and ELF or
  Mach-O emission.
* **32-bit x86** — no.
* **UEFI / freestanding kernels** — no.

## Toolchain requirements

* NASM 3.x (`tools/nasm/nasm.exe`, installed by the setup script)
* Visual Studio C++ build tools (for `link.exe` and its import libraries)
* Windows SDK 10 (for `kernel32.lib`)

`python tools/setup_toolchain.py` discovers all three and writes
`toolchain.conf`. The compiler refuses to build anything without it and tells
you to run that script.

## Verification performed

* `nasm -v` → NASM 3.02
* `link.exe` → MSVC 14.52.37025, SDK 10.0.26100.0
* `astra build examples/hello.ast` → 3.5 KB PE that prints `Hello, Astra!`
* Runtime links with `/NODEFAULTLIB kernel32.lib` and no CRT initialisers
