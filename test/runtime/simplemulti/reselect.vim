vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Positions(): list<list<number>>
  return mapnew(simplemulti#SelectionSnapshot().items, (_, item) => [item.lnum, item.col, item.length])
enddef

def Unavailable()
  var before = simplemulti#SelectionSnapshot()
  var tick = b:changedtick
  assert_false(simplemulti#CanReselect())
  assert_false(simplemulti#Reselect())
  assert_equal(before, simplemulti#SelectionSnapshot())
  assert_equal(tick, b:changedtick)
enddef

Unavailable()
assert_false(exists('b:simplemulti_state'))
setreg('"', 'untouched')
@/ = 'preserved'

# Keep the first field fixed. The whole last row stays unchanged but its
# selected fields must still get numbers. Column counts are UTF-8 bytes.
const SOURCE = ['甲,x10,x2', '乙,x8,x1,x3', '丙,x1,x2']
const SORTED = ['甲,x2,x10', '乙,x1,x3,x8', '丙,x1,x2']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
SimpleMultiSearch [^,]\+
SimpleMultiSlice line 2:
SimpleMultiFocusNext
var focus = simplemulti#Summary().primary
var events: list<bool> = []
def Observe()
  add(events, simplemulti#CanReselect())
enddef
autocmd User SimpleMultiChanged Observe()
SimpleMultiSort line natural
assert_equal(SORTED, getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_equal([true], events)
assert_false(simplemulti#CanUndoSelection())
doautocmd <nomodeline> TextChanged
assert_true(simplemulti#CanReselect())

g:simplemulti_max_selections = 6
Unavailable()
g:simplemulti_max_selections = 1000
setlocal readonly
Unavailable()
setlocal noreadonly nomodifiable
Unavailable()
setlocal modifiable
cursor(3, 1)
var pos = getcurpos()
var tick = b:changedtick
var seq = undotree().seq_cur
SimpleMultiReselect
assert_equal([true, false], events)
Unavailable()
assert_equal([true, false], events)
autocmd! User SimpleMultiChanged
assert_equal(focus, simplemulti#Summary().primary)
assert_equal(['x2', 'x10', 'x1', 'x3', 'x8', 'x1', 'x2'], simplemulti#SelectionTexts())
SimpleMultiAll
assert_equal(7, simplemulti#Summary().count)
SimpleMultiUndo
assert_equal({}, simplemulti#Summary())
feedkeys("\<Plug>(simplemulti-reselect)", 'xt')
assert_equal(pos, getcurpos())
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)
assert_equal('untouched', getreg('"'))
assert_equal('preserved', @/)

&l:undolevels = &l:undolevels
SimpleMultiTemplate {line}_{i:2}_{col}_{text}
assert_equal(['甲,1_01_5_x2,1_02_8_x10', '乙,2_01_5_x1,2_02_8_x3,2_03_11_x8',
  '丙,3_01_5_x1,3_02_8_x2'], getline(1, '$'))
assert_true(simplemulti#Reselect())
assert_equal('2_03_11_x8', simplemulti#SelectionTexts()[4])
SimpleMultiClear
silent undo
assert_equal(SORTED, getline(1, '$'))
Unavailable()
silent redo
Unavailable()
silent undo
silent undo
assert_equal(SOURCE, getline(1, '$'))
doautocmd <nomodeline> TextChanged
assert_equal([], prop_list(1) + prop_list(2) + prop_list(3))

# Even an unchanged row can have new boundaries after rotation. Adjacent
# values with no separator must remain separate regardless of their sizes.
enew!
setline(1, ['aaa', '猫x'])
assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 1}, {lnum: 1, col: 2, length: 2},
  {lnum: 2, col: 1, length: 3}, {lnum: 2, col: 4, length: 1}], {lnum: 2, col: 4}))
SimpleMultiRotate line -1
assert_equal(['aaa', 'x猫'], getline(1, '$'))
SimpleMultiSearch 猫
Unavailable()
assert_equal(['猫'], simplemulti#SelectionTexts())
SimpleMultiClear
assert_true(simplemulti#Reselect())
assert_equal(4, simplemulti#Summary().primary)
assert_equal([[1, 1, 2], [1, 3, 1], [2, 1, 1], [2, 2, 3]], Positions())
setreg('a', ['', '猫', 'x', '🐱'], 'V')
SimpleMultiPaste a
assert_true(simplemulti#Reselect())
assert_equal(['猫', 'x', '🐱'], simplemulti#SelectionTexts())
assert_equal(3, simplemulti#Summary().primary)
assert_equal([[1, 1, 3], [2, 1, 1], [2, 2, 4]], Positions())
SimpleMultiSubstitute /🐱//
assert_true(simplemulti#Reselect())
assert_equal(['猫', 'x'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
SimpleMultiDelete
assert_equal(['', ''], getline(1, '$'))
Unavailable()

# Insert and append select the new bytes, including those at a clamped
# cursor. Surround selects the entire wrapped value.
enew!
setline(1, ['abc', '', 'xy'])
cursor(1, 3)
:2SimpleMultiBelow
SimpleMultiInsert 猫
assert_true(simplemulti#Reselect())
assert_equal([[1, 3, 3], [2, 1, 3], [3, 3, 3]], Positions())
SimpleMultiAppend 号
assert_true(simplemulti#Reselect())
assert_equal([[1, 6, 3], [2, 4, 3], [3, 6, 3]], Positions())
assert_true(simplemulti#Surround('«', '»'))
assert_true(simplemulti#Reselect())
assert_equal(['«号»', '«号»', '«号»'], simplemulti#SelectionTexts())
SimpleMultiNumber 9
assert_true(simplemulti#Reselect())
SimpleMultiAdjust 1
assert_true(simplemulti#Reselect())
assert_equal(['10', '11', '12'], simplemulti#SelectionTexts())
assert_equal(['ab猫10c', '猫11', 'xy猫12'], getline(1, '$'))

enew!
setline(1, 'FOO foo Foo')
SimpleMultiSearch \cfoo
SimpleMultiReplace! id
assert_true(simplemulti#Reselect())
assert_equal(['ID', 'id', 'Id'], simplemulti#SelectionTexts())
SimpleMultiTransform upper
assert_true(simplemulti#Reselect())
SimpleMultiAppend 😀
assert_true(simplemulti#Reselect())
assert_equal([[1, 3, 4], [1, 10, 4], [1, 17, 4]], Positions())
SimpleMultiInsert :
assert_true(simplemulti#Reselect())
assert_equal([[1, 3, 1], [1, 11, 1], [1, 19, 1]], Positions())
assert_equal('ID:😀 ID:😀 ID:😀', getline(1))

# A joined grapheme is valid output but cannot be safely divided for the
# next edit. Refuse the entire set, even with other valid rows.
for pair in [['e', "\u0301"], ['🇨', '🇳'], ['👍', '🏻'], ["👩\u200d", '💻'], ['क', 'ा']]
  enew!
  setline(1, ['x', 'xx'])
  SimpleMultiSearch x
  setreg('a', ['ok'] + pair, 'V')
  SimpleMultiPaste a
  assert_equal(['ok', join(pair, '')], getline(1, '$'))
  Unavailable()
endfor
enew!
setline(1, ['ax', 'bx'])
SimpleMultiSearch x
simplemulti#Edit('replace', "\u0301")
Unavailable()
setline(1, 'xa')
:1SimpleMultiSearch x
simplemulti#Edit('replace', "👩\u200d")
Unavailable()
setline(1, 'xxxx')
:1SimpleMultiSearch x
setreg('a', ['🇨🇳', '🇺🇸', "e\u0301", '👩‍💻'], 'V')
SimpleMultiPaste a
assert_true(simplemulti#Reselect())
assert_equal(getreg('a', true, true), simplemulti#SelectionTexts())

# Results belong to a loaded buffer and its file identity. Check the tick
# even when TextChanged has not run, and reject renaming away and back.
enew!
var name = tempname()
execute 'file ' .. fnameescape(name)
setline(1, 'foo')
SimpleMultiSearch foo
SimpleMultiReplace bar
var original = bufnr()
enew!
Unavailable()
setline(1, 'xx')
SimpleMultiSearch x
SimpleMultiReplace a
assert_true(simplemulti#CanReselect())
setline(1, 'aa')
Unavailable()
execute 'buffer! ' .. original
assert_true(simplemulti#CanReselect())
execute 'file ' .. fnameescape(name .. '.new')
Unavailable()
execute 'file ' .. fnameescape(name)
Unavailable()
SimpleMultiSearch bar
SimpleMultiReplace baz
assert_true(simplemulti#CanReselect())
execute 'noautocmd file ' .. fnameescape(name .. '.other')
Unavailable()
SimpleMultiSearch baz
SimpleMultiReplace saved
var cwd = getcwd()
execute 'cd ' .. fnameescape(fnamemodify(name, ':h'))
assert_true(simplemulti#CanReselect())
silent write
Unavailable()
execute 'cd ' .. fnameescape(cwd)
delete(name .. '.other')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
