#!/usr/bin/env bash
# std.io.read_line and at_end with input from a pipe, a file and nowhere.
#   bash tools/test_std_io.sh COMPILER [flags]
# Prints "FAIL ..." lines and "input cases: passed N, failed M".
cd "$(dirname "$0")/.."
C=$1; shift
pass=0; fail=0
rm -f build/std_io_lines.owner build/std_io_lines.exe
$C build tests/std/input/std_io_lines.ast "$@" >/dev/null 2>&1
want() { # NAME INPUT(printf format) EXPECTED(printf format): the input piped and from a file
    local got how
    printf "$2" > build/std_io_lines.in
    for how in pipe file; do
        if [ $how = pipe ]; then got=$(cat build/std_io_lines.in | build/std_io_lines.exe 2>build/std_io_lines.err | tr -d '\r')
        else got=$(build/std_io_lines.exe < build/std_io_lines.in 2>build/std_io_lines.err | tr -d '\r'); fi
        if [ "$got" = "$(printf "$3")" ] && [ "$(tr -d '\r' < build/std_io_lines.err)" = done ]; then pass=$((pass+1))
        else fail=$((fail+1)); echo "FAIL input $1 ($how): $(echo "$got" | head -3 | tr '\n' '~')"; fi
    done
}
want none '' '0 0 true'
want one 'abc\n' '1:[abc]\n1 0 true'
want no_line_end 'abc\nlast' '1:[abc]\n2:[last]\n2 0 true'
want crlf 'a\r\nb\r\n' '1:[a]\n2:[b]\n2 0 true'
want empty_lines '\n\r\n\nx\n' '1:[]\n2:[]\n3:[]\n4:[x]\n4 0 true'
want lone_cr_kept_last 'a\r' '1:[a]\n1 0 true'
want longer_than_buffer "$(printf '%05000d' 0)\\n$(printf '%04095d' 0)\\n$(printf '%04094d' 0)\\r\\nend\\n" '1:[long]\n2:[long]\n3:[long]\n4:[end]\n4 0 true'
rm -f build/std_io_lines.*
echo "input cases: passed $pass, failed $fail"
[ $fail = 0 ]
