vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase smartcase
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

const STATE = {id: 0, nr: 0, idx: 0, changedtick: 0, items: 0}
const TEXT = ['TODO todo', 'x TODO', '中 FIXME TODO TODO', 'other TODO']
setline(1, TEXT)
&l:undolevels = &l:undolevels
const BUF = bufnr()

def Native(row: number, col: number): dict<any>
  return {bufnr: BUF, lnum: row, end_lnum: row, col: col, end_col: col + 4, text: TEXT[row - 1]}
enddef

# The first span of the current project row is excluded. Its first surviving
# span should remain primary, even after the entries return to file order.
var project = {bufnr: BUF, lnum: 3, end_lnum: 3, col: 5, end_col: 10, text: '中',
  user_data: {vimrc_grep: true, line: TEXT[2], matches: [[4, 9], [10, 14], [15, 19]]}}
var rows = [project, Native(1, 6), Native(1, 1), Native(2, 3), Native(4, 7)]
setqflist([], ' ', {items: rows, idx: 1})
setloclist(0, [], ' ', {items: rows, idx: 4})
const QF = getqflist(STATE)
const LL = getloclist(0, STATE)
cursor(1, 2)
const POS = getcurpos()
@/ = 'previous'
setreg('"', 'safe')
const TICK = b:changedtick
SimpleMultiSearch 中
const PREVIOUS = simplemulti#SelectionSnapshot().items
g:simplemulti_max_selections = -1
assert_equal(1000, call('simplemulti#MaximumSelections', []))
g:simplemulti_max_selections = 3
assert_equal(3, simplemulti#MaximumSelections())
assert_false(simplemulti#FromQuickfix())
assert_false(simplemulti#FromQuickfix(false, '^TODO$'))
:2,3SimpleMultiFromQuickfix ^TODO$
assert_equal(repeat(['TODO'], 3), simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
SimpleMultiAll
assert_equal([2, 3], simplemulti#SelectionLines())
assert_equal(TICK, b:changedtick)
SimpleMultiUndo
assert_equal(PREVIOUS, simplemulti#SelectionSnapshot().items)
:1,2SimpleMultiFromQuickfix! ^todo$
assert_equal(['TODO', 'todo', 'TODO'], simplemulti#SelectionTexts())
assert_equal(3, simplemulti#Summary().primary)
:1SimpleMultiFromQuickfix! ^TODO$
assert_equal(['TODO'], simplemulti#SelectionTexts())
assert_equal(POS, getcurpos())
assert_equal(LL, getloclist(0, STATE))
assert_equal(QF, getqflist(STATE))
assert_equal('previous', @/)
assert_equal('safe', getreg('"'))
var snapshot = simplemulti#SelectionSnapshot()
for pattern in ['\(', '\n', '\%V', 'unmatched', '^todo$']
  assert_false(simplemulti#FromQuickfix(false, pattern))
  assert_equal(snapshot, simplemulti#SelectionSnapshot())
endfor
assert_false(simplemulti#FromQuickfix(false, '', 1, 5))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiUndo
assert_equal(['TODO', 'todo', 'TODO'], simplemulti#SelectionTexts())

# Validate even a span that fails the text predicate, but let a limited
# source range omit stale rows on other lines.
var stale = extendnew(Native(4, 7), {text: 'different'})
for extra in [[stale], [Native(2, 3)], [extendnew(Native(3, 2), {end_col: 4})]]
  setqflist([], ' ', {items: [project, Native(2, 3)] + extra})
  assert_false(simplemulti#FromQuickfix(false, '^FIXME$'))
  assert_equal(['TODO', 'todo', 'TODO'], simplemulti#SelectionTexts())
endfor
setqflist([], ' ', {items: [project, stale, Native(2, 3)]})
assert_match('Result 2 is stale', execute('SimpleMultiFromQuickfix ^FIXME$'))
assert_equal(['TODO', 'todo', 'TODO'], simplemulti#SelectionTexts())
setqflist([], ' ', {items: [project, Native(2, 3), stale]})
:2,3SimpleMultiFromQuickfix ^TODO$
SimpleMultiReplace 新
assert_equal(['TODO todo', 'x 新', '中 FIXME 新 新', 'other TODO'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(TEXT, getline(1, '$'))

# A result or provider must not split joined emoji or skin-tone modifiers.
g:simplemulti_max_selections = 1000
for joined in ['👨‍👩‍👦', '👍🏽']
  setline(1, joined .. ' TODO')
  :1SimpleMultiSearch TODO
  assert_equal(['TODO'], simplemulti#SelectionTexts())
  var old = simplemulti#SelectionSnapshot()
  for col in [1, strlen(joined) - 3]
    var split = {lnum: 1, col: col, length: 4}
    assert_false(simplemulti#SelectRanges([split]))
    setqflist([], ' ', {items: [extendnew(Native(1, col), {text: getline(1)})]})
    assert_false(simplemulti#FromQuickfix())
    assert_equal(old, simplemulti#SelectionSnapshot())
  endfor
  assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: strlen(joined)}]))
  assert_equal([joined], simplemulti#SelectionTexts())
endfor

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
