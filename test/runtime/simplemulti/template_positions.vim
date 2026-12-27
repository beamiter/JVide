vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

setreg('"', 'preserved')
@/ = 'search'

# Original columns count bytes, including one byte for a tab. Expansion
# of the first field must never shift the column used by the next one.
const SOURCE = ['header', "\t猫 x 😀 x", '', "e\u0301xx", 'x']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
cursor(5, 1)
SimpleMultiSearch \Cx
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
SimpleMultiTemplate {line:2}:{col:2}:{i:2}:{n:2:7:-1}:{text}={line}.{col}.{i}
autocmd! User SimpleMultiChanged
assert_equal(['header', "\t猫 02:06:01:07:x=2.6.1 😀 02:13:02:06:x=2.13.2", '',
  "e\u030104:04:01:05:x=4.4.104:05:02:04:x=4.5.2", '05:01:01:03:x=5.1.1'], getline(1, '$'))
assert_equal(1, g:changes)
assert_equal({}, simplemulti#Summary())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(SOURCE, getline(1, '$'))
assert_equal([], prop_list(2) + prop_list(4) + prop_list(5))

# A wrapped word session starts at the bottom. Per-line indices follow
# the surviving selections in file order, even after removing a field.
enew!
setline(1, ['cat cat cat', '', 'cat'])
cursor(3, 1)
simplemulti#SelectNext(3)
assert_equal(3, simplemulti#GetState().items[0].lnum)
assert_true(simplemulti#Template('{line}.{col}.{i}'))
assert_equal(['1.1.1 1.5.2 1.9.3', '', '3.1.1'], getline(1, '$'))
SimpleMultiSearch \m\d\.\d\.\d
SimpleMultiSlice! line 2
assert_true(simplemulti#Template('{{line}}:{i:02}/{col:1}'))
assert_equal(['{line}:01/1 1.5.2 {line}:02/13', '', '{line}:01/1'], getline(1, '$'))

# Upward insertion cursors retain their clamped byte positions on short
# lines. The text field stays empty and i starts at one for every line.
enew!
setline(1, ['abc', '', '中xyz'])
cursor(3, 4)
:2SimpleMultiAbove
SimpleMultiTemplate ({line}.{col}.{i}{text})
assert_equal(['ab(1.3.1)c', '(2.1.1)', '中(3.4.1)xyz'], getline(1, '$'))

# Width is the only positional argument. Validate the complete template,
# including late errors and unchanged output, before touching any row.
enew!
setline(1, ['1 2', '1'])
SimpleMultiSearch \d
var saved = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var seq = undotree().seq_cur
for arg in ['{i}', '{LINE}', '{Col}', '{I}', '{line:}', '{i::}', '{ col}',
    '{line:-1}', '{i:65}', '{col:0x10}', '{col:1.5}', '{col:+}', '{i: 2}',
    '{line:9223372036854775808}', '{line:1:1}', '{col:2:3:4}', '{i:1:1}',
    '{n}{line}{col}{i}{other}', '{line}{n:0:9223372036854775806:1}']
  assert_false(simplemulti#Template(arg), arg)
endfor
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)
assert_true(simplemulti#Template('{line:+02}:{col:0}:{i:64}'))
var zeros = repeat('0', 63)
assert_equal(['01:1:' .. zeros .. '1 01:3:' .. zeros .. '2', '02:1:' .. zeros .. '1'], getline(1, '$'))
enew!
setline(1, repeat('x ', 1000))
SimpleMultiSearch x
saved = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Template(repeat('{col:64}', 300)))
assert_equal(saved, simplemulti#SelectionSnapshot())

# Excerpts crop different UTF-8 prefixes. Compare both sampled rows with
# their final values and verify that later rows continue the global count.
enew!
var left = repeat("中e\u0301", 3000)
var right = repeat('😀', 2250)
var lines = ['head', left .. 'x x' .. right, '', right .. 'x', 'x x']
setline(1, lines)
&l:undolevels = &l:undolevels
SimpleMultiSearch \Cx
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
g:simplemulti_preview_lines = 2
autocmd CmdlineLeave * Capture()
feedkeys(":SimpleMultiTemplate\<CR>{line}:{col}.{i}/{n}{text}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal(4, len(preview))
assert_match('\V2:18001.1/1x 2:18003.2/2x', get(preview, 1, ''))
assert_match('\V4:9001.1/3x', get(preview, 3, ''))
assert_equal([], popup_list())
assert_equal(['head', left .. '2:18001.1/1x 2:18003.2/2x' .. right, '',
  right .. '4:9001.1/3x', '5:1.1/4x 5:3.2/5x'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(lines, getline(1, '$'))
assert_equal('preserved', getreg('"'))
assert_equal('search', @/)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
