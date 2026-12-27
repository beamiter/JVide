vim9script

set nocompatible encoding=utf-8 hidden nomore nomagic ignorecase
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Start(lines: list<string>)
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  SimpleMultiSearch \m[^=,;]\+
enddef

assert_false(simplemulti#Slice('value 2'))
assert_false(simplemulti#CanSliceRows())
assert_false(simplemulti#SliceRows('2'))
assert_false(exists('b:simplemulti_state'))
assert_equal(['value'], getcompletion('SimpleMultiSlice! v', 'cmdline'))
assert_equal(['even', 'odd'], sort(getcompletion('SimpleMultiSlice value ', 'cmdline')))
assert_equal(['even', 'odd'], sort(getcompletion('SimpleMultiSliceRows! ', 'cmdline')))
assert_equal([], getcompletion('SimpleMultiSliceRows 2 ', 'cmdline'))

# Count interleaved occurrences in file order. Compare exact bytes,
# including case, combining accents and numeric leading zeros.
const VALUES = ['A,a,猫,A', '猫,a,é,🇨🇳', "e\u0301,A,猫,🇨🇳", 'a,A,x02,x2']
Start(VALUES)
const ALL = simplemulti#SelectionSnapshot().items
for [spec, positions] in [
    ['odd', [1, 2, 3, 7, 8, 9, 10, 11, 13, 15, 16]],
    ['even', [4, 5, 6, 12, 14]], ['-1', [7, 9, 11, 12, 13, 14, 15, 16]],
    ['2:-2', [4, 5, 6, 10]], ['-2::2', [5, 6, 7, 8, 9, 10, 15, 16]],
    ['2::9223372036854775807', [4, 5, 6, 12]], ['-9223372036854775808:1', [1, 2, 3, 7, 8, 9, 15, 16]]]
  assert_true(simplemulti#Slice("value\t" .. spec), spec)
  assert_equal(mapnew(positions, (_, i) => ALL[i - 1]), simplemulti#SelectionSnapshot().items, spec)
  SimpleMultiUndo
endfor
const BEFORE = simplemulti#SelectionSnapshot()
for args in ['value', 'value 0', 'value -1:-2', 'VALUE odd', 'line value 1', 'value 1 2',
    'value 1:2:', 'value 9223372036854775808', 'value -9223372036854775809', "value\u00a02"]
  assert_false(simplemulti#Slice(args), args)
  assert_false(simplemulti#Slice(args, true), args)
endfor
assert_false(simplemulti#Slice('value 5'))
assert_false(simplemulti#Slice('value :', true))
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
SimpleMultiSlice! value odd
assert_equal(['A', '猫', 'a', '🇨🇳', 'A'], simplemulti#SelectionTexts())
SimpleMultiUndo

# Wrap the live order, then keep the second of each selected value.
SimpleMultiRemove
SimpleMultiNext
assert_equal(ALL[0], simplemulti#GetState().items[-1])
SimpleMultiSlice value 2
assert_equal(mapnew([4, 5, 6, 12], (_, i) => ALL[i - 1]), simplemulti#SelectionSnapshot().items)
SimpleMultiAll
SimpleMultiNumber
assert_equal(['A,a,猫,1', '2,3,é,🇨🇳', "e\u0301,A,猫,4", VALUES[3]], getline(1, '$'))
silent undo
assert_equal(VALUES, getline(1, '$'))

# The middle column repeats on nonadjacent lines, with a comment outside
# every selection. Keep the primary field independently of the cursor.
const RECORDS = ['甲=apple,A;1', 'skip', '乙=梨,B;2', '丙=banana,A;3', '丁=kiwi,B;4', '戊=pear,A;5']
Start(RECORDS)
SimpleMultiSlice line 2:
assert_true(simplemulti#CanSliceRows())
assert_equal(['1', '2', '3'], getcompletion('SimpleMultiSliceRows odd ', 'cmdline'))
assert_equal(['-1', '-2', '-3'], getcompletion('SimpleMultiSliceRows! -2::2 -', 'cmdline'))
assert_equal(['+2'], getcompletion('SimpleMultiSliceRows 2 +2', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSliceRows 0 ', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSliceRows 1 2 ', 'cmdline'))
assert_true(simplemulti#FocusAt(4, 12, simplemulti#SelectionSnapshot().revision))
cursor(3, 5)
const POS = getcurpos()
const TICK = b:changedtick
const FIELDS = simplemulti#SelectionSnapshot().items
SimpleMultiSliceRows 2 2
assert_equal(['banana', 'A', '3', 'kiwi', 'B', '4'], simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
assert_equal(POS, getcurpos())
const PAIR = simplemulti#SelectionSnapshot().items
SimpleMultiUndo
assert_equal(FIELDS, simplemulti#SelectionSnapshot().items)
const SNAP = simplemulti#SelectionSnapshot()
for args in ['', '0 1', 'odd 2 1', 'line 2', 'value 2', '::0 -1', '-1:-3', '2:-1:0 1']
  assert_false(simplemulti#SliceRows(args), args)
  assert_false(simplemulti#SliceRows(args, true), args)
endfor
assert_false(simplemulti#SliceRows('2'))
assert_false(simplemulti#SliceRows(': 1', true))
assert_true(simplemulti#SliceRows(': 2'))
assert_equal(SNAP, simplemulti#SelectionSnapshot())
SimpleMultiRedo
assert_equal(PAIR, simplemulti#SelectionSnapshot().items)
SimpleMultiUndo
SimpleMultiSliceRows! odd -2
assert_equal(PAIR, simplemulti#SelectionSnapshot().items)
SimpleMultiUndo
assert_true(simplemulti#SliceRows(" \t-1\t+02 "))
assert_equal([5, 6], simplemulti#SelectionLines())
assert_equal(1, simplemulti#Summary().primary)
assert_equal(POS, getcurpos())
assert_equal(TICK, b:changedtick)
SimpleMultiAll
SimpleMultiTemplate [{text}]
assert_equal(RECORDS[: 3] + ['丁=[kiwi],[B];[4]', '戊=[pear],[A];[5]'], getline(1, '$'))
silent undo
assert_equal(RECORDS, getline(1, '$'))

# A whole-record key preserves field boundaries and ignores separators.
Start(['a,bc', 'ab,c', 'a:b,c', 'a,b:c', 'a;bc', 'ab;c', 'A,bc', 'a;bc'])
SimpleMultiSliceRows 2
assert_equal([5, 6], simplemulti#SelectionLines())
SimpleMultiUndo
SimpleMultiSliceRows -1
assert_equal([3, 4, 6, 7, 8], simplemulti#SelectionLines())

enew!
setline(1, ['word', 'other'])
SimpleMultiNext
SimpleMultiBelow
const MIXED = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Slice('value 1'))
assert_equal(MIXED, simplemulti#SelectionSnapshot())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
