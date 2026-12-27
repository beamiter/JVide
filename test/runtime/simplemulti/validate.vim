vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

# The source is a single read-only line. Check a different file's rows
# without touching the current selections, history or caller-owned order.
setline(1, 'here')
SimpleMultiSearch here
const SNAPSHOT = simplemulti#SelectionSnapshot()
const LINES = ["e\u0301", '🇨🇳中文']
const RANGES = [{lnum: 2, col: 9, length: 6}, {lnum: 1, col: 1, length: 3},
  {lnum: 2, col: 1, length: 8}]
setlocal readonly nomodifiable
assert_true(simplemulti#ValidateRanges(LINES, RANGES))
assert_true(call('simplemulti#ValidateRanges', [LINES, RANGES]))
assert_equal(9, RANGES[0].col)
assert_false(simplemulti#ValidateRanges([], RANGES))
assert_false(simplemulti#ValidateRanges(LINES, []))
assert_false(simplemulti#ValidateRanges([], [{lnum: 1, col: 1, length: 4}]))
assert_false(simplemulti#ValidateRanges(LINES, RANGES + [RANGES[0]]))
assert_false(simplemulti#ValidateRanges(LINES, [RANGES[0], {lnum: 2, col: 12, length: 3}]))
for item in [{}, {lnum: 3, col: 1, length: 1}, {lnum: 1, col: 1, length: 1},
    {lnum: 2, col: 1, length: 4}, {lnum: 2, col: 2, length: 7},
    {lnum: 1, col: '1', length: 3}, {lnum: 2, col: v:numbermax, length: 1}]
  assert_false(simplemulti#ValidateRanges(LINES, [item]), string(item))
endfor
g:simplemulti_max_selections = 2
assert_false(simplemulti#ValidateRanges(LINES, RANGES))
assert_equal(SNAPSHOT, simplemulti#SelectionSnapshot())
assert_equal('here', getline(1))
assert_true(simplemulti#UndoSelection())
assert_equal({}, simplemulti#Summary())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
