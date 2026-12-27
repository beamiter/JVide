vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

def Start(lines: list<string>, pattern: string = '\m[^,]\+')
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  assert_true(simplemulti#Search(1, line('$'), pattern))
enddef

def Unchanged(eligible: bool = false, args: string = '', descending: bool = false)
  var before = simplemulti#SelectionSnapshot()
  var undo = simplemulti#CanUndoSelection()
  var seq = undotree().seq_cur
  var tick = b:changedtick
  assert_equal(eligible, simplemulti#CanSortRows(), args)
  assert_false(simplemulti#SortRows(args, descending), args)
  assert_equal(before, simplemulti#SelectionSnapshot(), args)
  assert_equal(undo, simplemulti#CanUndoSelection(), args)
  assert_equal(seq, undotree().seq_cur, args)
  assert_equal(tick, b:changedtick, args)
enddef

Unchanged()
assert_equal(['natural'], getcompletion('SimpleMultiSortRows n', 'cmdline'))
assert_false(exists('b:simplemulti_state'))
setreg('"', 'kept')
@/ = 'unchanged'

# Different separators in each destination row, one wholly unselected
# line and labels excluded from the sort. Equal natural keys keep their
# original relative order in both directions, including exact duplicates.
const SOURCE = ['甲=apple,x10;A', 'skip', "\t乙=梨:x2;B", '丙=banana,x02:C', '丁=榴莲,x2;D']
const ORDERED = ['甲=梨,x2;B', 'skip', "\t乙=banana:x02;C", '丙=榴莲,x2:D', '丁=apple,x10;A']
Start(SOURCE, '\m[^=,;:]\+')
SimpleMultiSlice line 2:
SimpleMultiFocusNext
var primary = simplemulti#Summary().primary
var pos = getcurpos()
var spans = simplemulti#SelectionSnapshot().items
assert_true(simplemulti#CanSortRows())
assert_equal(['1', '2', '3', 'natural'], sort(getcompletion('SimpleMultiSortRows ', 'cmdline')))
assert_equal(['-1', '-2', '-3'], getcompletion('SimpleMultiSortRows! -', 'cmdline'))
assert_equal(['+2'], getcompletion('SimpleMultiSortRows +2', 'cmdline'))
assert_equal(['natural'], getcompletion('SimpleMultiSortRows! -2 n', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSortRows 2 natural ', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSortRows 0 ', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSortRows natural ', 'cmdline'))
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
SimpleMultiSortRows 2 natural
assert_equal(1, g:changes)
assert_equal(ORDERED, getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanSortRows())
assert_equal(pos, getcurpos())
SimpleMultiReselect
assert_equal(['梨', 'x2', 'B', 'banana', 'x02', 'C', '榴莲', 'x2', 'D', 'apple', 'x10', 'A'],
  simplemulti#SelectionTexts())
assert_equal(primary, simplemulti#Summary().primary)
Unchanged(true, '+02 natural')
assert_equal(2, g:changes)
&l:undolevels = &l:undolevels
SimpleMultiSortRows! -2 natural
assert_equal(SOURCE, getline(1, '$'))
assert_equal(3, g:changes)
autocmd! User SimpleMultiChanged
assert_true(simplemulti#Reselect())
assert_equal(spans, simplemulti#SelectionSnapshot().items)
assert_equal('kept', getreg('"'))
assert_equal('unchanged', @/)
silent undo
assert_equal(ORDERED, getline(1, '$'))
silent undo
assert_equal(SOURCE, getline(1, '$'))
doautocmd <nomodeline> TextChanged
assert_equal({}, simplemulti#Summary())
assert_equal([], prop_list(1) + prop_list(3) + prop_list(4) + prop_list(5))

# Byte order is case-sensitive. Re-add a removed field at the end of
# the session, forcing file-order grouping before the rows are moved.
Start(['v2,a', 'v10,b', 'v2,c', 'V2,d'])
SimpleMultiRemove
assert_false(simplemulti#CanSortRows())
SimpleMultiNext
assert_equal(1, simplemulti#GetState().items[-1].lnum)
feedkeys("\<Plug>(simplemulti-sort-rows)", 'xt')
assert_equal(['V2,d', 'v10,b', 'v2,a', 'v2,c'], getline(1, '$'))
SimpleMultiReselect
feedkeys("\<Plug>(simplemulti-sort-rows-descending)", 'xt')
assert_equal(['v2,a', 'v2,c', 'v10,b', 'V2,d'], getline(1, '$'))
SimpleMultiReselect
SimpleMultiSortRows natural
assert_equal(['V2,d', 'v2,a', 'v2,c', 'v10,b'], getline(1, '$'))
SimpleMultiReselect
assert_true(simplemulti#SortRows('-1', true))
assert_equal(['V2,d', 'v2,c', 'v10,b', 'v2,a'], getline(1, '$'))
SimpleMultiReselect
assert_true(simplemulti#SortRows("+2\tnatural"))
assert_equal(['v2,a', 'v10,b', 'v2,c', 'V2,d'], getline(1, '$'))

# Long decimal runs and combining marks use the same comparison as
# SimpleMultiSort. Spellings and the other selected values stay paired.
var big = 'v1' .. repeat('0', 100)
var small = 'v' .. repeat('9', 100)
Start(['A,' .. big, 'B,猫9️⃣11', 'C,猫09️⃣2', 'D,' .. small, 'E,猫9️⃣02'])
SimpleMultiSortRows 2 natural
assert_equal(['D,' .. small, 'A,' .. big, 'C,猫09️⃣2', 'E,猫9️⃣02', 'B,猫9️⃣11'], getline(1, '$'))

# Moving two isolated indicators into adjacent slots would form one flag.
enew!
setline(1, ['ab', '🇦,🇧'])
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 1, length: 1}, {lnum: 1, col: 2, length: 1},
  {lnum: 2, col: 1, length: 4}, {lnum: 2, col: 6, length: 4}]))
Unchanged(true, '', true)
assert_false(simplemulti#CanReselect())

for lines in [['a,b,c,d'], ['a', 'b', 'c', 'd'], ['a,b', 'c,d,e'], ['a,b,c', 'd']]
  Start(lines)
  Unchanged()
endfor
enew!
setline(1, ['x', 'x', 'x', 'x'])
:3SimpleMultiBelow
Unchanged()
Start(['c,d', 'a,b'])
for args in ['0', '-0', '3', '-3', '1 2', 'natural 2', '2 natural x', 'NATURAL',
    '1.0', '2n', '--1', '+', 'line', '0x1', '２', '9223372036854775807',
    '-9223372036854775808', '9223372036854775808', '-9223372036854775809']
  Unchanged(true, args)
endfor
g:simplemulti_max_selections = 3
Unchanged()
g:simplemulti_max_selections = 1000
setlocal readonly
Unchanged()
setlocal noreadonly nomodifiable
Unchanged()
setlocal modifiable undolevels=-1
Unchanged()
setlocal undolevels<
setline(1, 'changed')
Unchanged()

# Charge long unselected suffixes once per source line. An over-budget
# table must not start a partial sort even when the key is one byte long.
var tail = repeat('z', 1024 * 1024 - 4)
Start(['cd' .. tail, 'ab'], '\m[a-d]')
assert_true(simplemulti#SortRows())
assert_true(getline(1, '$') ==# ['ab' .. tail, 'cd'])
assert_true(simplemulti#Reselect())
assert_equal(['a', 'b', 'c', 'd'], simplemulti#SelectionTexts())
Start(['cd' .. tail, 'ab!'], '\m[a-d]')
Unchanged(true, '2 natural')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
