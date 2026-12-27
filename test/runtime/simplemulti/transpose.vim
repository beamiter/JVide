vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

def Start(lines: list<string>, pattern: string = '[^,]\+')
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  assert_true(simplemulti#Search(1, line('$'), pattern))
enddef

def Unchanged(eligible: bool = false)
  var selected = simplemulti#SelectionSnapshot()
  var previous = simplemulti#CanUndoSelection()
  var tick = b:changedtick
  var seq = undotree().seq_cur
  assert_equal(eligible, simplemulti#CanTranspose())
  assert_false(simplemulti#Transpose())
  assert_false(simplemulti#Transpose(true))
  assert_equal(tick, b:changedtick)
  assert_equal(seq, undotree().seq_cur)
  assert_equal(selected, simplemulti#SelectionSnapshot())
  assert_equal(previous, simplemulti#CanUndoSelection())
enddef

Unchanged()
assert_false(exists('b:simplemulti_state'))
setreg('"', 'keep')
@/ = 'untouched'

# Preserve labels, punctuation and the unselected line. Output positions
# remain a 2 by 3 grid, so reading by columns again would not undo it.
const SOURCE = ['  甲=apple,猫;003', 'skip', "\t乙=β,🍀;e\u0301"]
const RESULT = ['  甲=apple,β;猫', 'skip', "\t乙=🍀,003;e\u0301"]
Start(SOURCE, '[^=,;]\+')
SimpleMultiSlice line 2:
SimpleMultiFocusNext
var primary = simplemulti#Summary().primary
var original = simplemulti#SelectionSnapshot().items
var pos = getcurpos()
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
assert_true(simplemulti#CanTranspose())
SimpleMultiTranspose
assert_equal(RESULT, getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanTranspose())
assert_true(simplemulti#CanReselect())
assert_equal(1, g:changes)
assert_equal(pos, getcurpos())
SimpleMultiReselect
assert_equal(primary, simplemulti#Summary().primary)
assert_equal(['apple', 'β', '猫', '🍀', '003', "e\u0301"], simplemulti#SelectionTexts())
assert_equal(2, g:changes)
assert_true(simplemulti#CanTranspose())
&l:undolevels = &l:undolevels
SimpleMultiTranspose!
assert_equal(3, g:changes)
autocmd! User SimpleMultiChanged
assert_equal(SOURCE, getline(1, '$'))
assert_true(simplemulti#Reselect())
assert_equal(original, simplemulti#SelectionSnapshot().items)
assert_equal('keep', getreg('"'))
assert_equal('untouched', @/)
silent undo
assert_equal(RESULT, getline(1, '$'))
assert_false(simplemulti#CanReselect())
silent undo
assert_equal(SOURCE, getline(1, '$'))
doautocmd <nomodeline> TextChanged
assert_equal({}, simplemulti#Summary())
assert_equal([], prop_list(1) + prop_list(3))

# Inverse is a permutation of the current fields and needs no saved edit.
# Re-add a removed field last, so the session is out of file order.
const TALL = ['a,b', 'c,d', 'e,f']
Start(TALL)
SimpleMultiRemove
assert_false(simplemulti#CanTranspose())
SimpleMultiNext
assert_equal(1, simplemulti#GetState().items[-1].col)
assert_equal(1, simplemulti#GetState().items[-1].lnum)
feedkeys("\<Plug>(simplemulti-transpose-inverse)", 'xt')
assert_equal(['a,d', 'b,e', 'c,f'], getline(1, '$'))
SimpleMultiReselect
feedkeys("\<Plug>(simplemulti-transpose)", 'xt')
assert_equal(TALL, getline(1, '$'))
SimpleMultiReselect
assert_true(simplemulti#Transpose())
assert_equal(['a,c', 'e,b', 'd,f'], getline(1, '$'))
SimpleMultiReselect
assert_true(simplemulti#Transpose(true))
assert_equal(TALL, getline(1, '$'))

# Adjacent fields can move a boundary even when the row text is unchanged.
# Reselect must preserve the new lengths so the inverse can split them.
enew!
setline(1, ['aaaaaa', 'aaaβ猫'])
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 1, length: 1}, {lnum: 1, col: 2, length: 2}, {lnum: 1, col: 4, length: 3},
  {lnum: 2, col: 1, length: 3}, {lnum: 2, col: 4, length: 2}, {lnum: 2, col: 6, length: 3}]))
assert_true(simplemulti#Transpose())
assert_equal(['aaaaaa', 'βaaa猫'], getline(1, '$'))
SimpleMultiReselect
assert_equal(['a', 'aaa', 'aa', 'β', 'aaa', '猫'], simplemulti#SelectionTexts())
assert_true(simplemulti#Transpose(true))
assert_equal(['aaaaaa', 'aaaβ猫'], getline(1, '$'))

# If new neighbors would form one flag, or a mark would join the
# separator in front of it, the full transaction must be rejected.
enew!
setline(1, ['🇦x', '🇧y'])
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 1, length: 4}, {lnum: 1, col: 5, length: 1},
  {lnum: 2, col: 1, length: 4}, {lnum: 2, col: 5, length: 1}]))
Unchanged(true)
enew!
setline(1, ['a,b', "\u0301d,e"])
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 1, length: 1}, {lnum: 1, col: 3, length: 1},
  {lnum: 2, col: 1, length: 3}, {lnum: 2, col: 5, length: 1}]))
Unchanged(true)

# Reject single rows, single columns, uneven counts (including an equal
# average), cursors, stale text and unsupported buffer options.
for lines in [['a,b,c,d'], ['a', 'b', 'c', 'd'], ['a,b', 'c,d,e'], ['a,b,c', 'd']]
  Start(lines)
  Unchanged()
endfor
Start(['a,b', 'b,a'])
Unchanged(true)
SimpleMultiClear
enew!
setline(1, ['abc', 'abc', 'abc', 'abc'])
:3SimpleMultiBelow
Unchanged()
Start(['a,b', 'c,d'])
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
setline(1, 'stale')
Unchanged()

# Very long fields and tails span the read windows. The budget charges
# every source line once even when only the first few cells are selected.
var left = repeat('猫', 2730) .. '😀'
var right = repeat("e\u0301", 6000)
var long = [left .. ',' .. right, 'x,y']
Start(long)
# An imported list can visit the later part of a long line first.
SimpleMultiLoclist
var reversed = reverse(getloclist(0))
SimpleMultiClear
setloclist(0, [], ' ', {items: reversed})
assert_true(simplemulti#FromLoclist())
assert_true(simplemulti#Transpose())
assert_true(getline(1, '$') ==# [left .. ',x', right .. ',y'])
SimpleMultiReselect
assert_true(simplemulti#Transpose(true))
assert_true(getline(1, '$') ==# long)
var tail = repeat('z', 1024 * 1024 - 4)
Start(['ab' .. tail, 'cd'], '[a-d]')
assert_true(simplemulti#Transpose())
assert_true(getline(1, '$') ==# ['ac' .. tail, 'bd'])
SimpleMultiReselect
assert_true(simplemulti#Transpose(true))
Start(['ab' .. tail, 'cd!'], '[a-d]')
Unchanged(true)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
