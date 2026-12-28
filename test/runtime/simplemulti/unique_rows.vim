vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Start(lines: list<string>, pattern: string = '\m[^,]\+')
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  assert_true(simplemulti#Search(1, line('$'), pattern))
enddef

def Reject(eligible: bool = false, args: string = '')
  var snapshot = simplemulti#SelectionSnapshot()
  var state = [simplemulti#CanUndoSelection(), b:changedtick, undotree().seq_cur, getcurpos()]
  assert_equal(eligible, simplemulti#CanUniqueRows(), args)
  assert_false(simplemulti#UniqueRows(args), args)
  assert_false(simplemulti#UniqueRows(args, true), args)
  assert_equal(eligible, simplemulti#CanRepeatedRows(), args)
  assert_false(simplemulti#RepeatedRows(args), args)
  assert_false(simplemulti#RepeatedRows(args, true), args)
  assert_equal(eligible, simplemulti#CanCountRows(), args)
  assert_false(simplemulti#CountRows('1 ' .. args), args)
  assert_false(simplemulti#CountRows('1 ' .. args, true), args)
  assert_equal(eligible, simplemulti#CanSliceRows(), args)
  assert_false(simplemulti#SliceRows('1 ' .. args), args)
  assert_false(simplemulti#SliceRows('1 ' .. args, true), args)
  assert_equal(snapshot, simplemulti#SelectionSnapshot(), args)
  assert_equal(state, [simplemulti#CanUndoSelection(), b:changedtick, undotree().seq_cur, getcurpos()], args)
enddef

Reject()
assert_equal([], getcompletion('SimpleMultiUniqueRows ', 'cmdline'))
assert_false(exists('b:simplemulti_state'))

# The search includes labels and a comment. Only retained fields count.
# A surviving primary stays primary even if the cursor points elsewhere.
const SOURCE = ['甲=apple,A;1', 'skip', '乙=梨,B;2', '丙=banana,A;3']
Start(SOURCE, '\m[^=,;]\+')
SimpleMultiSlice line 2:
assert_true(simplemulti#CanUniqueRows())
assert_equal(['1', '2', '3'], getcompletion('SimpleMultiUniqueRows ', 'cmdline'))
assert_equal(['-1', '-2', '-3'], getcompletion('SimpleMultiUniqueRows! -', 'cmdline'))
assert_equal(['+2'], getcompletion('SimpleMultiUniqueRows +2', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiUniqueRows 1 ', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiUniqueRows n', 'cmdline'))
assert_true(simplemulti#FocusAt(4, 12, simplemulti#SelectionSnapshot().revision))
cursor(3, 5)
@/ = 'kept'
setreg('"', 'untouched')
const BEFORE = simplemulti#SelectionSnapshot()
const PRIMARY = simplemulti#Summary().primary
const POS = getcurpos()
const TICK = b:changedtick
const SEQ = undotree().seq_cur
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
SimpleMultiUniqueRows
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
SimpleMultiUniqueRows! 2
assert_equal(1, g:changes)
assert_equal(['梨', 'B', '2', 'banana', 'A', '3'], simplemulti#SelectionTexts())
assert_equal([3, 4], simplemulti#SelectionLines())
assert_equal(PRIMARY - 3, simplemulti#Summary().primary)
assert_equal([], prop_list(1))
assert_equal(POS, getcurpos())
assert_equal(TICK, b:changedtick)
assert_equal(SEQ, undotree().seq_cur)
assert_equal('kept', @/)
assert_equal('untouched', getreg('"'))
assert_equal(SOURCE, getline(1, '$'))
SimpleMultiAll
assert_true(simplemulti#UniqueRows(" \t-02\t ", true))
assert_equal(1, g:changes)
cursor(1, 1)
SimpleMultiUndo
assert_equal(2, g:changes)
autocmd! User SimpleMultiChanged
assert_equal(BEFORE.items, simplemulti#SelectionSnapshot().items)
assert_equal(PRIMARY, simplemulti#Summary().primary)
assert_equal(POS, getcurpos())

# If the primary was discarded use the first retained field. SelectAll
# and a subsequent edit stay within that subset. Native undo undoes text.
SimpleMultiUniqueRows -2
assert_equal(['apple', 'A', '1', '梨', 'B', '2'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
SimpleMultiAll
SimpleMultiTemplate [{text}]
assert_equal(['甲=[apple],[A];[1]', 'skip', '乙=[梨],[B];[2]', '丙=banana,A;3'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(SOURCE, getline(1, '$'))

# Tuples compare exact bytes. Neither concatenation nor joining with a
# colon or a tab can identify these rows. Separators are not part of a key.
Start(['a,bc', 'ab,c', 'a:b,c', 'a,b:c', "a\tb,c", "a,b\tc", 'a;bc', 'ab;c',
  'A,bc', 'é,🇨🇳', "e\u0301,🇨🇳", 'é;🇨🇳'], '\m[^,;]\+')
feedkeys("\<Plug>(simplemulti-unique-rows)", 'xt')
assert_equal([1, 2, 3, 4, 5, 6, 9, 10, 11], simplemulti#SelectionLines())
SimpleMultiUndo
feedkeys("\<Plug>(simplemulti-unique-rows-last)", 'xt')
assert_equal([3, 4, 5, 6, 7, 8, 9, 11, 12], simplemulti#SelectionLines())
SimpleMultiUndo
assert_true(simplemulti#UniqueRows('-1'))
assert_equal([1, 2, 4, 6, 10], simplemulti#SelectionLines())

# Compare spellings, even when numeric values or case-insensitive keys
# would tie. Move the first item to the end of the live selection list.
Start(['x2,a', 'x02,b', 'X2,c', 'x2,d'])
SimpleMultiRemove
SimpleMultiNext
assert_equal(1, simplemulti#GetState().items[-1].lnum)
SimpleMultiUniqueRows +01
assert_equal(['x2', 'a', 'x02', 'b', 'X2', 'c'], simplemulti#SelectionTexts())
SimpleMultiUndo
assert_equal(1, simplemulti#GetState().items[-1].lnum)
SimpleMultiUniqueRows! -2
assert_equal(['x02', 'b', 'X2', 'c', 'x2', 'd'], simplemulti#SelectionTexts())

# Even when all active keys are unique, freeze the reduced provider set.
# Undo brings back the option of selecting previously removed candidates.
Start(['hidden,0', 'aa,1', 'bb,2'])
SimpleMultiRemove
SimpleMultiRemove
assert_equal([2, 3], simplemulti#SelectionLines())
SimpleMultiUniqueRows
SimpleMultiAll
assert_equal([2, 3], simplemulti#SelectionLines())
SimpleMultiUndo
SimpleMultiAll
assert_equal([1, 2, 3], simplemulti#SelectionLines())

# Selecting a single surviving row must not bring back other candidates.
Start(['red,1', 'red,2', 'red,3'])
SimpleMultiUniqueRows! 1
SimpleMultiAll
assert_false(simplemulti#CanUniqueRows())
assert_equal(['red', '3'], simplemulti#SelectionTexts())
SimpleMultiUndo
assert_equal([1, 2, 3], simplemulti#SelectionLines())

for lines in [['a,b,c,d'], ['a', 'b', 'c', 'd'], ['a,b,c', 'a,b'], ['a,b,c', 'a']]
  Start(lines)
  Reject()
endfor
enew!
setline(1, ['x', 'x', 'x', 'x'])
:3SimpleMultiBelow
Reject()
Start(['a,b', 'a,b'])
for arg in ['0', '-0', '+0', '3', '-3', '2 natural', 'natural', '1 2', '+', '--1', '0x1', '２',
    '1.0', "1\n", "1\u00a0", '9223372036854775807', '-9223372036854775808',
    '9223372036854775808', '-9223372036854775809']
  Reject(true, arg)
endfor
SimpleMultiUniqueRows 1|let g:injected = 1
assert_false(exists('g:injected'))
g:simplemulti_max_selections = 3
Reject()
g:simplemulti_max_selections = 1000
setlocal readonly
Reject()
setlocal noreadonly nomodifiable
Reject()
setlocal modifiable undolevels=-1
Reject()
setlocal undolevels<
setline(1, 'changed')
Reject()

# Charge whole lines once, including a long unselected suffix.
var tail = repeat('z', 1024 * 1024 - 4)
Start(['ab' .. tail, 'ab'], '\m[ab]')
assert_true(simplemulti#UniqueRows())
assert_equal([1], simplemulti#SelectionLines())
SimpleMultiUndo
assert_equal([1, 2], simplemulti#SelectionLines())
assert_true(simplemulti#CountRows('2'))
assert_true(simplemulti#SliceRows('2'))
assert_equal([2], simplemulti#SelectionLines())
Start(['ab' .. tail, 'ab!'], '\m[ab]')
Reject(true)
Reject(true, '1')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
