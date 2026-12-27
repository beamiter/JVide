vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

setreg('"', 'keep')
@/ = 'original'
assert_false(simplemulti#Template('{n}'))
assert_false(exists('b:simplemulti_state'))
assert_equal('<Cmd>SimpleMultiTemplate<CR>', maparg('<Plug>(simplemulti-template)', 'n'))

# File order across a wrapped word selection. One edit notification, one undo.
var original = ['中 tmp tmp', 'between', 'tmp 😀 tmp']
setline(1, original)
&l:undolevels = &l:undolevels
cursor(3, 10)
simplemulti#SelectNext(3)
assert_equal(3, simplemulti#GetState().items[0].lnum)
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1
SimpleMultiTemplate user_{n:3}_{text}
assert_equal(['中 user_001_tmp user_002_tmp', 'between', 'user_003_tmp 😀 user_004_tmp'], getline(1, '$'))
assert_equal(1, g:changes)
autocmd! User SimpleMultiChanged
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanUndoSelection())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(original, getline(1, '$'))
assert_equal([], prop_list(1) + prop_list(3))

# Fields are independent. Each occurrence in a row refers to the same
# selection index, including counters that cross zero or grow beyond width.
enew!
setline(1, ['猫猫', "e\u0301 😀"])
SimpleMultiSearch \m\S
assert_true(simplemulti#Template('{{{n:1:+09}}} {text}:{n:2:2:-2}/{n}/{n}'))
assert_equal(['{9} 猫:02/1/1{10} 猫:00/2/2', "{11} e\u0301:-02/3/3 {12} 😀:-04/4/4"], getline(1, '$'))
enew!
setline(1, 'e')
SimpleMultiSearch e
assert_true(simplemulti#Template("{text}\u0301/{n}\ufe0f\u20e3"))
assert_equal("e\u0301/1\ufe0f\u20e3", getline(1))

# Neither literal template bytes nor substituted text are executed,
# interpreted as replacement syntax or scanned for more placeholders.
enew!
setline(1, '{n} \1&')
SimpleMultiSearch \m\S\+
SimpleMultiTemplate \=|let g:injected=1|{{n}}/{text}/{text}/\n
assert_equal('\=|let g:injected=1|{n}/{n}/{n}/\n \=|let g:injected=1|{n}/\1&/\1&/\n', getline(1))
assert_false(exists('g:injected'))

# Insertion cursors consume no source bytes. A mixed set can include
# both a replacement and a zero-width insertion in the same edit.
enew!
setline(1, ['abc', '', '中xyz'])
cursor(3, 4)
:2SimpleMultiAbove
SimpleMultiTemplate {text}{n:2:7:0}
assert_equal(['ab07c', '07', '中07xyz'], getline(1, '$'))
enew!
setline(1, ['one', 'one', 'three'])
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
assert_true(simplemulti#Template('{n}({text})'))
assert_equal(['1(one)', '2(one)', '3()three'], getline(1, '$'))

# Reject the entire batch, including malformed final fields and overflow
# reached only at the third selection. A no-op preserves selection history.
enew!
setline(1, '1,2,3')
SimpleMultiSearch \d
var saved = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var sequence = undotree().seq_cur
for arg in ['{text}', '{n}', 'literal', '{{n}}', '{', '}', '{}', '{TEXT}',
    '{N}', '{n}{bad}', '{text:1}', '{n}{', '{n}}', '{n:}', '{n::1}',
    '{n:3:}', '{n:3:1:}', '{n:3:1:1:2}', '{n:3:1 0}', '{n:3:0x20}',
    '{n:-1}', '{n:65}', '{n: 3}', '{n:0:9223372036854775808}',
    '{n:0:-9223372036854775809}', '{n}{n:3:9223372036854775806:1}',
    '{n:3:-9223372036854775807:-1}', '{n:0:0:-9223372036854775808}',
    "{text}\r", "\n{n}"]
  assert_false(simplemulti#Template(arg), arg)
endfor
setlocal readonly
assert_false(simplemulti#Template('a{n}'))
setlocal noreadonly nomodifiable
assert_false(simplemulti#Template('a{n}'))
setlocal modifiable undolevels=-1
assert_false(simplemulti#Template('a{n}'))
setlocal undolevels=1000
g:simplemulti_max_selections = 2
assert_false(simplemulti#Template('a{n}'))
g:simplemulti_max_selections = 1000
assert_equal('1,2,3', getline(1))
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanUndoSelection())
assert_equal(tick, b:changedtick)
assert_equal(sequence, undotree().seq_cur)

# Interactive preview samples complete source lines in file order. The
# template can be incomplete while typing and still be corrected in place.
enew!
setline(1, ['one two', 'three'])
&l:undolevels = &l:undolevels
SimpleMultiSearch \m\k\+
saved = simplemulti#SelectionSnapshot()
tick = b:changedtick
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
# In Ex mode input() ignores Escape. End the empty answer explicitly
# so EOF cannot make the process exit before the assertions below.
feedkeys(":SimpleMultiTemplate\<CR>_{n}\<C-U>\<CR>", 'xt')
feedkeys(":SimpleMultiTemplate\<CR>\<CR>", 'xt')
feedkeys(":SimpleMultiTemplate\<CR>_{x}\<CR>", 'xt')
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_equal(tick, b:changedtick)
assert_equal([], popup_list())
feedkeys("\<Plug>(simplemulti-template)id_{n:2}_{text}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal(['1 - one two', '1 + id_01_one id_02_two'], preview)
assert_equal([], popup_list())
assert_equal(['id_01_one id_02_two', 'id_03_three'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(['one two', 'three'], getline(1, '$'))

# Changes during input() invalidate the pending transaction, even if
# the replacement selection happens to have exactly the same positions.
SimpleMultiSearch \m\k\+
tick = b:changedtick
def Reselect()
  if getcmdtype() ==# '@'
    simplemulti#Search(1, 2, '\m\k\+')
  endif
enddef
autocmd CmdlineLeave * Reselect()
feedkeys(":SimpleMultiTemplate\<CR>_{n}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal(tick, b:changedtick)
assert_equal(3, simplemulti#Summary().count)
autocmd CmdlineLeave * if getcmdtype() ==# '@' | g:simplemulti_max_selections = 1 | endif
feedkeys(":SimpleMultiTemplate\<CR>_{n}\<CR>", 'xt')
autocmd! CmdlineLeave
g:simplemulti_max_selections = 1000
assert_equal(tick, b:changedtick)
assert_equal(3, simplemulti#Summary().count)
setline(2, 'changed')
assert_false(simplemulti#Template('_{n}'))
assert_equal(['one two', 'changed'], getline(1, '$'))

# Guard repeated and distinct counters before building large intermediate
# results. A costly preview may be skipped but Enter still applies the edit.
enew!
setline(1, repeat('x ', 1000))
SimpleMultiSearch x
saved = simplemulti#SelectionSnapshot()
tick = b:changedtick
assert_false(simplemulti#Template(repeat('{n:64}', 300)))
assert_false(simplemulti#Template(join(mapnew(range(300), (_, i) => '{n:64:' .. i .. '}'), '')))
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_equal(tick, b:changedtick)
preview = []
autocmd CmdlineLeave * Capture()
feedkeys(":SimpleMultiTemplate\<CR>" .. repeat('{n}', 9) .. "\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal([], preview)
assert_equal(repeat('1', 9) .. ' ', strpart(getline(1), 0, 10))
assert_equal(repeat('1000', 9) .. ' ', strpart(getline(1), strlen(getline(1)) - 37))

enew!
setline(1, repeat('x', 32768))
assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 32768}]))
tick = b:changedtick
assert_false(simplemulti#Template(repeat('{text}', 513)))
assert_false(simplemulti#Template(repeat('中', 1364) .. 'xy{n}'))
assert_equal(tick, b:changedtick)
assert_true(simplemulti#Template(repeat('中', 1364) .. 'x{n}'))
assert_equal(repeat('中', 1364) .. 'x1', getline(1))

# A prompt may work on local excerpts. The original byte offsets must
# survive Unicode clipping at both ends and remain valid for undo.
enew!
var prefix = repeat("中e\u0301", 3000)
var suffix = repeat('😀', 2500)
var start = strlen(prefix) + 1
setline(1, [prefix .. 'one two' .. suffix, 'end'])
&l:undolevels = &l:undolevels
assert_true(simplemulti#SelectRanges([{lnum: 1, col: start, length: 3},
  {lnum: 1, col: start + 4, length: 3}, {lnum: 2, col: 1, length: 3}]))
g:simplemulti_preview_lines = 2
preview = []
autocmd CmdlineLeave * Capture()
feedkeys(":SimpleMultiTemplate\<CR>{n}{text}\<CR>", 'xt')
assert_equal(4, len(preview))
assert_match('….*one two.*…', get(preview, 0, ''))
assert_match('….*1one 2two.*…', get(preview, 1, ''))
assert_equal('2 + 3end', get(preview, 3, ''))
assert_equal([prefix .. '1one 2two' .. suffix, '3end'], getline(1, '$'))
silent undo
assert_equal([prefix .. 'one two' .. suffix, 'end'], getline(1, '$'))

# Two distant edits need more than the sample budget. Confirmation still
# changes both, with no partial preview or truncated text in between.
enew!
var gap = repeat('a', 1024 * 1024)
setline(1, 'X' .. gap .. 'Y')
assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 1},
  {lnum: 1, col: strlen(gap) + 2, length: 1}]))
preview = []
feedkeys(":SimpleMultiTemplate\<CR>{n}\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal([], preview)
assert_true(getline(1) ==# '1' .. gap .. '2')
assert_equal('keep', getreg('"'))
assert_equal('original', @/)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
