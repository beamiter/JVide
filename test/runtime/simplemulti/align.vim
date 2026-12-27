vim9script

set nocompatible encoding=utf-8 hidden nomore tabstop=4 nolist
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

def Start(lines: list<string>, pattern: string)
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  assert_true(simplemulti#Search(1, line('$'), pattern))
enddef

def Unchanged(right: bool = false)
  var selection = simplemulti#SelectionSnapshot()
  var seq = undotree().seq_cur
  var tick = b:changedtick
  assert_false(simplemulti#Align(right))
  assert_equal(tick, b:changedtick)
  assert_equal(seq, undotree().seq_cur)
  assert_equal(selection, simplemulti#SelectionSnapshot())
enddef

assert_false(simplemulti#CanAlign())
assert_false(simplemulti#Align())
assert_false(exists('b:simplemulti_state'))
setreg('"', 'safe')
@/ = 'untouched'

# Unequal row lengths, CJK and composition. Each later column uses the
# earlier padding. Omitted rows and fields without peers stay intact.
const SOURCE = ['a=x;1', 'long=xxx;2', 'absent', '中=x;3', "e\u0301=aa;4;5", 'a=z']
Start(SOURCE, '[=;]')
SimpleMultiFocusNext
var primary = simplemulti#Summary().primary
var original = simplemulti#SelectionTexts()
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
assert_true(simplemulti#CanAlign())
feedkeys("\<Plug>(simplemulti-align)", 'xt')
assert_equal(['a   =x  ;1', 'long=xxx;2', 'absent', '中  =x  ;3', "e\u0301   =aa ;4;5", 'a   =z'],
  getline(1, '$'))
assert_equal(1, g:changes)
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanAlign())
assert_true(simplemulti#Reselect())
assert_equal(primary, simplemulti#Summary().primary)
assert_equal(original, simplemulti#SelectionTexts())
assert_equal(2, g:changes)
Unchanged()
assert_equal(2, g:changes)
autocmd! User SimpleMultiChanged
assert_equal('safe', getreg('"'))
assert_equal('untouched', @/)
silent undo
assert_equal(SOURCE, getline(1, '$'))
doautocmd <nomodeline> TextChanged
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanReselect())

# A double-width character starting at the screen's last cell must not
# acquire an extra byte of padding (or a showbreak) from the soft wrap.
var edge = winwidth(0) - getwininfo(win_getid())[0].textoff - 1
var prefix = repeat('a', edge)
Start([prefix .. '中=', prefix .. 'xxx='], '=')
setlocal wrap linebreak showbreak=>>
assert_true(simplemulti#Align())
assert_true(&l:wrap)
assert_equal([prefix .. '中 =', prefix .. 'xxx='], getline(1, '$'))
setlocal nowrap
SimpleMultiReselect
Unchanged()
assert_false(&l:wrap)

# The first field moves across a tab stop, changing how much a later tab
# expands. A fixed number of extra cells per row would produce bad columns.
Start(["a=\t;", 'long=x;', "\t=;"], '[=;]')
SimpleMultiAlign
assert_equal(["a   =\t;", 'long=x  ;', "\t=   ;"], getline(1, '$'))
SimpleMultiReselect
assert_equal(['=', ';', '=', ';', '=', ';'], simplemulti#SelectionTexts())
SimpleMultiReplace :
assert_equal(["a   :\t:", 'long:x  :', "\t:   :"], getline(1, '$'))

# With nonuniform stops the tab after the first field expands to column 7.
Start(["x=\t;", 'aa=;'], '[=;]')
if exists('+vartabstop')
  setlocal vartabstop=2,5
  assert_true(simplemulti#Align())
  assert_equal(["x =\t;", 'aa=    ;'], getline(1, '$'))
  setlocal vartabstop=
endif

# Right-align values by their display width and keep only those values
# available to the next operation, even when the earlier fields change.
Start(['a,1,2', 'b,30,400', '字,1,50'], '\d\+')
feedkeys("\<Plug>(simplemulti-align-end)", 'xt')
assert_equal(['a, 1,  2', 'b,30,400', '字,1, 50'], getline(1, '$'))
assert_true(simplemulti#Reselect())
assert_equal(['1', '2', '30', '400', '1', '50'], simplemulti#SelectionTexts())
Unchanged(true)
SimpleMultiAdjust 1
assert_equal(['a, 2,  3', 'b,31,401', '字,2, 51'], getline(1, '$'))

Start(['猫,a', "e\u0301,中", 'x,word'], '[^,]\+')
SimpleMultiAlign!
assert_equal(['猫,   a', " e\u0301,  中", ' x,word'], getline(1, '$'))
SimpleMultiReselect
assert_equal(['猫', 'a', "e\u0301", '中', 'x', 'word'], simplemulti#SelectionTexts())

# A tab inside a value can absorb some inserted spaces. Find the least
# padding that hits the target, or cancel earlier columns on a miss.
Start(["a\tB", "longer\tC"], '.\+')
SimpleMultiAlign!
assert_equal(["   a\tB", "longer\tC"], getline(1, '$'))
SimpleMultiReselect
assert_equal(["a\tB", "longer\tC"], simplemulti#SelectionTexts())
Start(["a,x\tA", 'bb,zzzzzzz'], '[^,]\+')
Unchanged(true)
assert_false(simplemulti#CanReselect())

# A leading combining mark may be valid at byte zero but would attach to
# an inserted space. Neither edge may lose a field or change other rows.
for value in ["\u0301x", "\u200dx", "\u093ex", "\U0001f3fbx"]
  enew!
  setline(1, ['xx', value, '          z'])
  assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 2},
    {lnum: 2, col: 1, length: strlen(value)}, {lnum: 3, col: 11, length: 1}]))
  Unchanged()
  Unchanged(true)
  assert_false(simplemulti#CanReselect())
endfor

# Wrapped word groups are processed by file order. An unchanged field is
# still part of the result even on a completely unchanged row.
enew!
setline(1, ['xx xx', '    xx  xx'])
cursor(2, 9)
simplemulti#SelectNext(4)
assert_true(simplemulti#CanAlign())
assert_true(simplemulti#Align())
assert_equal(['    xx  xx', '    xx  xx'], getline(1, '$'))
SimpleMultiReselect
assert_equal(['xx', 'xx', 'xx', 'xx'], simplemulti#SelectionTexts())

# Check eligibility without modifying an unsupported or stale session.
Start(['a=x=z', 'b'], '=')
assert_false(simplemulti#CanAlign())
Unchanged()
SimpleMultiClear
cursor(1, 1)
SimpleMultiBelow
assert_false(simplemulti#CanAlign())
Unchanged()
Start(['x', ' x'], 'x')
g:simplemulti_max_selections = 1
assert_false(simplemulti#CanAlign())
Unchanged()
g:simplemulti_max_selections = 1000
setlocal readonly
assert_false(simplemulti#CanAlign())
Unchanged()
setlocal noreadonly nomodifiable
assert_false(simplemulti#CanAlign())
Unchanged()
setlocal modifiable undolevels=-1
assert_false(simplemulti#CanAlign())
Unchanged()
setlocal undolevels<
setline(1, 'edited')
assert_false(simplemulti#CanAlign())
Unchanged()

# Fail before any edit on oversized columns, source text or total padding.
Start(['x', repeat('a', 4097) .. 'x'], 'x')
Unchanged()
Start(['x', ' x' .. repeat('a', 1024 * 1024)], 'x')
Unchanged()
Start([repeat('a', 4096) .. 'x'] + repeat(['x'], 257), 'x')
Unchanged()
Start([repeat('a', 4096) .. 'x', 'x'], 'x')
assert_true(simplemulti#Align())
assert_equal(repeat(' ', 4096) .. 'x', getline(2))

# Cross a byte-window boundary inside a multibyte character. Retain an
# arbitrary suffix, without making it part of the selected results.
var accent = "e\u0301"
var long = repeat(accent, 3000)
var tail = repeat('尾', 10000)
Start(['=' .. long .. ';' .. tail, 'zz=short;'], '[=;]')
assert_true(simplemulti#Align())
assert_equal(['  =' .. long .. ';' .. tail, 'zz=short' .. repeat(' ', 2995) .. ';'], getline(1, '$'))
assert_true(simplemulti#Reselect())
assert_equal(['=', ';', '=', ';'], simplemulti#SelectionTexts())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
