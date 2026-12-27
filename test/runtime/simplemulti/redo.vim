vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

def Snapshot(): list<any>
  var state = simplemulti#GetState()
  return [state.kind, state.primary, state.items, state.keys, get(state, 'ranges', []),
    state.word, get(state, 'mixed', false), getcurpos()]
enddef

def Available(buf: number = 0): list<bool>
  return [simplemulti#CanUndoSelection(buf), simplemulti#CanRedoSelection(buf)]
enddef

assert_equal([false, false], Available())
assert_false(simplemulti#RedoSelection())
assert_false(exists('b:simplemulti_state'))
assert_equal('<Cmd>SimpleMultiRedo<CR>', maparg('<Plug>(simplemulti-redo)', 'n'))

# Restore both the selection provider and the focus at the time of undo.
# The real cursor need not be in the primary field. Observers should see
# the updated history position exactly once per transition.
const SOURCE = ['甲=apple,A;1', '乙=梨,B;2', '丙=banana,A;3']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
const TICK = b:changedtick
const SEQ = undotree().seq_cur
@/ = 'search'
setreg('"', 'register')
SimpleMultiSearch [^=,;]\+
SimpleMultiSlice line 2:
SimpleMultiFocusNext
cursor(3, 5)
const NINE = Snapshot()
SimpleMultiUniqueRows! 2
SimpleMultiFocusNext
cursor(1, 3)
const SIX = Snapshot()
const OLD = simplemulti#SelectionSnapshot()
var events: list<list<bool>> = []
def Observe()
  add(events, Available())
enddef
autocmd User SimpleMultiChanged Observe()
SimpleMultiUndo
assert_equal(NINE, Snapshot())
assert_equal([[true, true]], events)
assert_false(simplemulti#FocusAt(3, 5, OLD.revision))
feedkeys("\<Plug>(simplemulti-redo)", 'xt')
assert_equal(SIX, Snapshot())
assert_equal([[true, true], [true, false]], events)
assert_true(simplemulti#SelectionSnapshot().revision > OLD.revision)
assert_false(simplemulti#RedoSelection())
assert_equal(2, len(events))
autocmd! User SimpleMultiChanged
assert_equal([], prop_list(1))
assert_equal(3, len(prop_list(2)))
assert_equal(SOURCE, getline(1, '$'))
assert_equal(TICK, b:changedtick)
assert_equal(SEQ, undotree().seq_cur)
assert_equal('search', @/)
assert_equal('register', getreg('"'))

# Invalid and repeated operations and focus changes preserve the forward
# branch. Undo after redo returns to the focus just left.
SimpleMultiUndo
assert_false(simplemulti#Search(1, 3, 'absent'))
assert_false(simplemulti#Slice('0'))
assert_false(simplemulti#SelectRanges([{lnum: 1, col: 2, length: 1}]))
assert_false(simplemulti#Template('{text}'))
assert_true(simplemulti#Slice(':'))
SimpleMultiAll
SimpleMultiNext
SimpleMultiSkip
SimpleMultiFocusNext
cursor(1, 5)
assert_true(simplemulti#SelectRanges(simplemulti#SelectionSnapshot().items))
SimpleMultiFocusPrev
const FOCUS = Snapshot()
assert_equal([true, true], Available())
assert_true(simplemulti#RedoSelection())
assert_equal(SIX, Snapshot())
SimpleMultiUndo
assert_equal(FOCUS, Snapshot())
SimpleMultiSlice line 2
assert_equal(['A', 'B', 'A'], simplemulti#SelectionTexts())
assert_false(simplemulti#RedoSelection())
SimpleMultiUndo
assert_equal(FOCUS, Snapshot())
SimpleMultiRedo
assert_equal(['A', 'B', 'A'], simplemulti#SelectionTexts())

# Clearing and removing the last member both produce an empty state.
# Repeated Clear is a no-op. Do not resurrect old text properties.
SimpleMultiClear
const EMPTY = Snapshot()
SimpleMultiUndo
SimpleMultiRedo
assert_equal(EMPTY, Snapshot())
assert_equal([], prop_list(1) + prop_list(2) + prop_list(3))
SimpleMultiUndo
SimpleMultiSlice 1
assert_false(simplemulti#CanRedoSelection())
SimpleMultiRemove
SimpleMultiUndo
assert_equal(['A'], simplemulti#SelectionTexts())
SimpleMultiRedo
assert_equal({}, simplemulti#Summary())
SimpleMultiUndo
SimpleMultiUndo
assert_equal(['A', 'B', 'A'], simplemulti#SelectionTexts())
SimpleMultiRedo
SimpleMultiRedo
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#RedoSelection())

# The underlying candidates matter even when the visible spans match.
enew!
setline(1, 'a b c d')
SimpleMultiSearch \k
SimpleMultiRemove
const THREE = Snapshot()
SimpleMultiAll
SimpleMultiUndo
assert_equal(THREE, Snapshot())
SimpleMultiSlice :
assert_false(simplemulti#CanRedoSelection())
SimpleMultiUndo
assert_equal(THREE, Snapshot())
SimpleMultiRedo
SimpleMultiAll
assert_equal(['b', 'c', 'd'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiAll
assert_equal(['a', 'b', 'c', 'd'], simplemulti#SelectionTexts())

# A counted gesture occupies one slot. Lowering the cap temporarily must
# not consume the redo step. Each buffer has its own independent position.
enew!
setline(1, ['one one', 'two one', 'one one'])
cursor(3, 5)
const WORD_BUF = bufnr()
feedkeys("3\<Plug>(simplemulti-next)", 'xt')
const WRAPPED = Snapshot()
SimpleMultiUndo
assert_equal([false, true], Available())
SimpleMultiClear
assert_false(simplemulti#UndoSelection())
g:simplemulti_max_selections = 3
assert_equal([false, false], Available())
assert_false(simplemulti#RedoSelection())
g:simplemulti_max_selections = 1000
assert_equal([false, true], Available())
enew!
assert_equal([false, false], Available())
assert_equal([false, true], Available(WORD_BUF))
setline(1, ['中ab', '', "\tfoo", 'abcdef', '中a'])
cursor(3, 2)
:2SimpleMultiAbove
const ABOVE = Snapshot()
:2SimpleMultiBelow
const MIX = Snapshot()
SimpleMultiUndo
SimpleMultiUndo
assert_equal([false, true], Available())
SimpleMultiRedo
assert_equal(ABOVE, Snapshot())
SimpleMultiRedo
assert_equal(MIX, Snapshot())
SimpleMultiUndo
const VERTICAL_BUF = bufnr()
execute 'buffer ' .. WORD_BUF
SimpleMultiRedo
assert_equal(WRAPPED, Snapshot())
SimpleMultiAll
assert_equal(5, simplemulti#Summary().count)
assert_equal([true, true], Available(VERTICAL_BUF))
execute 'bunload! ' .. VERTICAL_BUF
assert_equal([false, false], Available(VERTICAL_BUF))

# A text edit invalidates both directions immediately, even before
# TextChanged or if native undo brings the original bytes back.
SimpleMultiUndo
assert_equal([true, true], Available())
&l:undolevels = &l:undolevels
setline(1, 'other')
assert_equal([false, false], Available())
assert_false(simplemulti#RedoSelection())
silent undo
assert_equal('one one', getline(1))
assert_equal([false, false], Available())
doautocmd <nomodeline> TextChanged
assert_equal([], prop_list(1) + prop_list(2) + prop_list(3))

# Reselect records a fresh, reversible selection on the post-edit bytes.
# A new Reselect from empty replaces the abandoned redo branch.
enew!
setline(1, ['banana,x10', '梨,x2'])
&l:undolevels = &l:undolevels
SimpleMultiSearch [^,]\+
SimpleMultiSlice 2:
SimpleMultiUndo
assert_equal([true, true], Available())
SimpleMultiSortRows 2 natural
assert_equal([false, false], Available())
assert_true(simplemulti#CanReselect())
SimpleMultiReselect
const RESULT = Snapshot()
SimpleMultiUndo
assert_true(simplemulti#CanReselect())
assert_equal([false, true], Available())
SimpleMultiRedo
assert_equal(RESULT, Snapshot())
assert_false(simplemulti#CanReselect())
SimpleMultiUndo
SimpleMultiReselect
assert_equal([true, false], Available())
assert_equal(RESULT, Snapshot())
SimpleMultiUndo
silent undo
assert_equal([false, false], Available())
assert_false(simplemulti#CanReselect())
silent redo
assert_equal([false, false], Available())
doautocmd <nomodeline> TextChanged
assert_equal([], prop_list(1) + prop_list(2))

# Saving modified text changes the tick, including while the current
# selection is empty. A later fresh selection starts its own history.
enew!
setline(1, 'save')
SimpleMultiSearch save
SimpleMultiUndo
assert_true(simplemulti#CanRedoSelection())
var file = tempname()
try
  execute 'silent write ' .. fnameescape(file)
  assert_equal([false, false], Available())
  SimpleMultiSearch save
  SimpleMultiUndo
  assert_equal([false, true], Available())
  SimpleMultiRedo
  assert_equal([true, false], Available())
finally
  delete(file)
endtry

# Undo and redo share 32 transitions. Walking them repeatedly never
# drops another entry, including after a new branch from the middle.
enew!
setline(1, repeat('v ', 42))
for i in range(40)
  SimpleMultiNext
endfor
for pass in range(2)
  for count in range(40, 9, -1)
    assert_true(simplemulti#UndoSelection())
    assert_equal(count, simplemulti#Summary().count)
  endfor
  assert_equal([false, true], Available())
  for count in range(10, 41)
    assert_true(simplemulti#RedoSelection())
    assert_equal(count, simplemulti#Summary().count)
  endfor
  assert_equal([true, false], Available())
endfor
for i in range(16)
  SimpleMultiUndo
endfor
SimpleMultiClear
assert_false(simplemulti#CanRedoSelection())
for i in range(17)
  assert_true(simplemulti#UndoSelection())
endfor
assert_equal(9, simplemulti#Summary().count)
assert_false(simplemulti#CanUndoSelection())
for i in range(17)
  assert_true(simplemulti#RedoSelection())
endfor
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanRedoSelection())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
