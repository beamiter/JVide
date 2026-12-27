vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Start(lines: list<string>, pattern: string = '\m[^,;]\+')
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  assert_true(simplemulti#Search(1, line('$'), pattern))
enddef

def Snapshot(): list<any>
  return [simplemulti#SelectionSnapshot().items, simplemulti#Summary().primary, getcurpos()]
enddef

assert_false(simplemulti#Repeated())
assert_false(simplemulti#RepeatedRows())
assert_false(simplemulti#CanRepeatedRows())
assert_false(exists('b:simplemulti_state'))

# Exact bytes across all active selections, including the first of three.
# Preserve the primary even though the cursor is on a discarded field.
const TEXT = ['猫,a,A,猫', "é,e\u0301,a,猫,🇨🇳", '🇨🇳,x2,x02']
Start(TEXT)
assert_true(simplemulti#FocusAt(3, 1, simplemulti#SelectionSnapshot().revision))
cursor(1, 7)
const BEFORE = Snapshot()
const TICK = b:changedtick
const SEQ = undotree().seq_cur
@/ = 'unchanged'
setreg('"', 'untouched')
feedkeys("\<Plug>(simplemulti-repeated)", 'xt')
assert_equal(['猫', 'a', '猫', 'a', '猫', '🇨🇳', '🇨🇳'], simplemulti#SelectionTexts())
assert_equal(7, simplemulti#Summary().primary)
assert_equal(BEFORE[2], getcurpos())
const REPEATED = Snapshot()
SimpleMultiUndo
assert_equal(BEFORE, Snapshot())
SimpleMultiRedo
assert_equal(REPEATED, Snapshot())
SimpleMultiAll
assert_equal(REPEATED, Snapshot())
SimpleMultiUndo
feedkeys("\<Plug>(simplemulti-repeated-once)", 'xt')
assert_equal(['A', 'é', "e\u0301", 'x2', 'x02'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
assert_false(simplemulti#CanRedoSelection())
assert_equal(BEFORE[2], getcurpos())
assert_equal([TEXT, TICK, SEQ], [getline(1, '$'), b:changedtick, undotree().seq_cur])
assert_equal(['unchanged', 'untouched'], [@/, getreg('"')])

# A rejected empty result and a no-op must leave redo and the revision intact.
SimpleMultiSlice 1
SimpleMultiUndo
const DISTINCT = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Repeated())
assert_true(simplemulti#Repeated(true))
assert_equal(DISTINCT, simplemulti#SelectionSnapshot())
SimpleMultiRedo
assert_equal(['A'], simplemulti#SelectionTexts())
assert_false(simplemulti#Repeated())
assert_true(simplemulti#Repeated(true))

# Count active selections only. Freeze the smaller provider even if all
# of its current items survive. Undo restores the original candidates.
Start(['a,a,b'])
SimpleMultiRemove
SimpleMultiRepeated!
SimpleMultiAll
assert_equal(['a', 'b'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiAll
assert_equal(['a', 'a', 'b'], simplemulti#SelectionTexts())
setlocal readonly
assert_false(simplemulti#Repeated())
setlocal noreadonly
setline(1, 'stale')
assert_false(simplemulti#Repeated(true))

enew!
setline(1, ['x', 'x'])
SimpleMultiBelow
const VERTICAL = Snapshot()
assert_false(simplemulti#Repeated())
assert_false(simplemulti#Repeated(true))
assert_equal(VERTICAL, Snapshot())

# Row keys exclude gaps, use ordered fields and preserve field boundaries.
Start(['a,bc', 'ab,c', 'a:b,c', 'a,b:c', 'a;bc', 'A,bc', 'a,bc'])
assert_true(simplemulti#CanRepeatedRows())
assert_equal(['1', '2'], getcompletion('SimpleMultiRepeatedRows ', 'cmdline'))
assert_equal(['-1', '-2'], getcompletion('SimpleMultiRepeatedRows! -', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiRepeatedRows 1 ', 'cmdline'))
feedkeys("\<Plug>(simplemulti-repeated-rows)", 'xt')
assert_equal([1, 5, 7], simplemulti#SelectionLines())
const SAME = simplemulti#SelectionSnapshot()
assert_false(simplemulti#RepeatedRows('', true))
assert_true(simplemulti#RepeatedRows())
assert_equal(SAME, simplemulti#SelectionSnapshot())
SimpleMultiUndo
feedkeys("\<Plug>(simplemulti-repeated-rows-once)", 'xt')
assert_equal([2, 3, 4, 6], simplemulti#SelectionLines())

# Skip labels and a comment, then compare by the middle column.
const FRUIT = ['甲=apple,A;1', 'skip', '乙=梨,B;2', '丙=banana,A;3']
Start(FRUIT, '\m[^=,;]\+')
SimpleMultiSlice line 2:
assert_true(simplemulti#FocusAt(4, 12, simplemulti#SelectionSnapshot().revision))
cursor(3, 5)
const FULL = Snapshot()
SimpleMultiRepeatedRows 2
assert_equal(['apple', 'A', '1', 'banana', 'A', '3'], simplemulti#SelectionTexts())
assert_equal(5, simplemulti#Summary().primary)
assert_equal(FULL[2], getcurpos())
const PAIR = Snapshot()
SimpleMultiUndo
assert_equal(FULL, Snapshot())
assert_false(simplemulti#RepeatedRows())
SimpleMultiRedo
assert_equal(PAIR, Snapshot())
SimpleMultiUndo
SimpleMultiRepeatedRows! -2
assert_equal(['梨', 'B', '2'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
assert_false(simplemulti#CanRepeatedRows())
SimpleMultiUndo
assert_true(simplemulti#RepeatedRows(" \t+02\t"))
SimpleMultiAll
SimpleMultiTemplate [{text}]
assert_equal(['甲=[apple],[A];[1]', 'skip', '乙=梨,B;2', '丙=[banana],[A];[3]'], getline(1, '$'))
silent undo
assert_equal(FRUIT, getline(1, '$'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
