#!/usr/bin/env bash
# Build the language server and formatter, build/self/astra-lsp.exe (docs/LSP.md):
# the front end of the compiler written in Astra and lsp/, one program.
#   bash tools/build_lsp.sh [compiler]     default: build/self/astrac.exe
cd "$(dirname "$0")/.."
set -e
mkdir -p build/self build/lsp
front="00_base 08_files 10_lexer 20_types 25_modules 30_parser 32_generics 40_sema 45_escape
       82_toml 89_sha256 90_deps 91_archive 92_resolve"
files="selfhost/00_base.ast lsp/05_host.ast"
for f in $front; do [ "$f" = 00_base ] || files="$files selfhost/$f.ast"; done
cat $files lsp/9*.ast | tr -d '\r' > build/lsp/astra-lsp.ast
"${1:-build/self/astrac.exe}" build build/lsp/astra-lsp.ast
# an editor may be running the old one: Windows lets it be renamed, not replaced
rm -f build/self/astra-lsp.old.exe 2>/dev/null || true
if ! cp build/astra-lsp.exe build/self/astra-lsp.exe 2>/dev/null; then
  mv build/self/astra-lsp.exe build/self/astra-lsp.old.exe
  cp build/astra-lsp.exe build/self/astra-lsp.exe
  echo "the old server is still running; restart it in the editor"
fi
