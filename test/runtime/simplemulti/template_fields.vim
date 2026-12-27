vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

# Surviving fields can form ragged rows. Reference the same original
# bytes throughout the row, even after an earlier replacement grew.
const SOURCE = ['A,梨,桃,梨', '', 'B,桃,梨']
const RESULT = ['A,01.1:梨/梨=梨-01/03,01.2:梨/梨=桃-01/02,01.3:梨/梨=梨-02/03',
  '', 'B,02.1:桃/梨=桃-02/02,02.2:桃/梨=梨-03/03']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
SimpleMultiSearch \m[^,]\+
SimpleMultiSlice line 2:
SimpleMultiTemplate {row:2}.{i}:{field:1}/{field:-1}={text}-{occurrence:2}/{count:2}
assert_equal(RESULT, getline(1, '$'))
assert_false(simplemulti#CanUndoSelection())
assert_true(simplemulti#Reselect())
assert_equal(split(RESULT[0], ',')[1 :] + split(RESULT[2], ',')[1 :], simplemulti#SelectionTexts())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(SOURCE, getline(1, '$'))
assert_false(simplemulti#CanReselect())
silent redo
doautocmd <nomodeline> TextChanged
assert_equal(RESULT, getline(1, '$'))

# The first selection can wrap to the top. Repeating a placeholder never
# advances a counter, and references are literal even when they look like tokens.
enew!
setline(1, ['a a', '', 'a'])
cursor(3, 1)
simplemulti#SelectNext(2)
assert_equal(3, simplemulti#GetState().items[0].lnum)
SimpleMultiTemplate {row}{row}:{occurrence}/{count}.{occurrence}/{count}
assert_equal(['11:1/3.1/3 11:2/3.2/3', '', '22:3/3.3/3'], getline(1, '$'))
enew!
setline(1, '{n},\1&,🐱')
SimpleMultiSearch \m[^,]\+
SimpleMultiTemplate {{field:3}}{field:-3}{field:+02}{field:-1}
assert_equal(join(repeat(['{field:3}{n}\1&🐱'], 3), ','), getline(1))

# Equal keys are byte-identical, even with 'ignorecase' and Unicode marks.
enew!
setline(1, ["é e\u0301 É", "e\u0301 é é"])
SimpleMultiSearch \m\S\+
SimpleMultiTemplate {occurrence}/{count}
assert_equal(['1/3 1/2 1/1', '2/2 2/3 3/3'], getline(1, '$'))

# Empty insertion cursors are fields too. Their count spans the whole
# session, and their row numbers follow source order when inserting upward.
enew!
setline(1, ['abc', '', '中xyz'])
cursor(3, 4)
:2SimpleMultiAbove
SimpleMultiTemplate ({field:1}{field:-1}{row}.{occurrence}/{count})
assert_equal(['ab(1.1/3)c', '(2.2/3)', '中(3.3/3)xyz'], getline(1, '$'))
enew!
setline(1, ['one', 'one', 'three'])
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
SimpleMultiTemplate [{field:1}{occurrence}/{count}]
assert_equal(['[one1/2]', '[one2/2]', '[1/1]three'], getline(1, '$'))

# A missing field in a later row invalidates the whole edit and preview.
# Invalid or unchanged output also leaves a pending selection redo intact.
enew!
setline(1, ['x x', '', 'x'])
SimpleMultiSearch x
SimpleMultiSlice 1
SimpleMultiUndo
var saved = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var seq = undotree().seq_cur
for arg in ['{field}', '{field:}', '{field:0}', '{field:-00}', '{field:+}', '{field: 1}',
    '{field:1:1}', '{field:0x1}', '{field:1.0}', '{Field:1}', '{row}{field:2}',
    '{field:-2}', '{field:9223372036854775807}', '{field:9223372036854775808}',
    '{field:-9223372036854775808}', '{field:-9223372036854775809}',
    '{row:-1}', '{occurrence:65}', '{count:}', '{count:1:2}', '{row:1:1}',
    '{occurrence:0:0}', '{COUNT}', '{field:1}', '{field:-1}']
  assert_false(simplemulti#Template(arg), arg)
endfor
var preview: list<string> = []
def Capture()
  if getcmdtype() ==# '@'
    for id in popup_list()
      if getwinvar(id, 'simplemulti_preview', 0)
        preview = getbufline(winbufnr(id), 1, '$')
      endif
    endfor
  endif
enddef
g:simplemulti_preview_lines = 1
autocmd CmdlineLeave * Capture()
feedkeys(":SimpleMultiTemplate\<CR>{n}{field:2}\<CR>", 'xt')
assert_equal([], preview)
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanRedoSelection())
assert_true(simplemulti#Template('{row:64}{occurrence:+02}{count:0}'))
var zeros = repeat('0', 63)
assert_equal([zeros .. '1013 ' .. zeros .. '1023', '', zeros .. '2033'], getline(1, '$'))
assert_false(simplemulti#CanRedoSelection())

# Excerpts may omit a long prefix and later lines. Totals must include
# hidden rows. Correcting a field in place must reuse the original snapshot.
enew!
var left = repeat("中e\u0301", 3000)
setline(1, [left .. 'x y', '', 'x y y'])
SimpleMultiSearch \m[xy]
feedkeys(":SimpleMultiTemplate\<CR>{field:3}\<C-U>{field:-1}/{count}:{occurrence}={text}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal(2, len(preview))
assert_match('\Vy/2:1=x y/3:1=y', get(preview, 1, ''))
assert_equal([left .. 'y/2:1=x y/3:1=y', '', 'y/2:2=x y/3:2=y y/3:3=y'], getline(1, '$'))
assert_equal([], popup_list())

# The complete result can exceed the 1 MiB preview budget. Keep showing
# a small first row even when a later field fans out across many slots.
enew!
var long = repeat('f', 4096)
setline(1, ['a,b', long .. repeat(',b', 256)])
SimpleMultiSearch \m[^,]\+
preview = []
autocmd CmdlineLeave * Capture()
feedkeys(":SimpleMultiTemplate\<CR>{field:1}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal(['1 - a,b', '1 + a,a'], preview)
assert_equal('a,a', getline(1))
assert_equal(4096 * 257 + 256, strlen(getline(2)))

# Reject both repeated references and fan-out from a single large field
# before constructing replacement strings, in either indexing direction.
enew!
setline(1, repeat('A', 65536) .. repeat(',x', 256))
SimpleMultiSearch \m[^,]\+
saved = simplemulti#SelectionSnapshot()
tick = b:changedtick
assert_false(simplemulti#Template('{field:1}'))
assert_false(simplemulti#Template(repeat('{field:-257}', 320)))
assert_equal(tick, b:changedtick)
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_true(simplemulti#Template('{field:-1}'))
assert_equal(join(repeat(['x'], 257), ','), getline(1))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
