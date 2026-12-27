vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase smartcase
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
@/ = 'keep search'
setreg('"', 'keep register')
assert_false(simplemulti#Substitute('/x/y/'))
assert_false(exists('b:simplemulti_state'))

# Anchors and captures belong to each selection, including adjacent spans.
# Leave unselected occurrences and gaps intact even when the byte widths vary.
const ORIGINAL = ['中 api_get api_écho keep', 'api_get', 'api_中文🚀']
setline(1, ORIGINAL)
&l:undolevels = &l:undolevels
:1SimpleMultiSearch \S\+
assert_true(simplemulti#SelectRanges([
  {lnum: 3, col: 1, length: strlen('api_中文')},
  {lnum: 1, col: 5, length: 7},
  {lnum: 1, col: 13, length: strlen('api_écho')},
  {lnum: 1, col: 13 + strlen('api_écho'), length: 5}]))
SimpleMultiSubstitute /^api_\(.*\)$/client_\u\1/
assert_equal(['中 client_Get client_Écho keep', 'api_get', 'client_中文🚀'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_equal('keep search', @/)
assert_equal('keep register', getreg('"'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(ORIGINAL, getline(1, '$'))

enew!
setline(1, 'abcABC abcABC ABCabc')
&l:undolevels = &l:undolevels
for [rule, expected] in [
    ['/abc/[&]/', '[abc]ABC [abc]ABC [ABC]abc'],
    ['/ABC/x/', 'abcx abcx xabc'],
    ['/abc//gI', 'ABC ABC ABC'],
    ['/\Cabc/_/gi', '_ABC _ABC ABC_'],
    ['/abc\C/_/gi', '_ABC _ABC ABC_'],
    ['/\cABC/_/gI', '__ __ __'],
    ['#ABC#\L&#ig', 'abcabc abcabc abcabc'],
    ['@a\|b@-@gi', '--c--C --c--C --C--c'],
    ['/\%#=1abc/中/Ig', '中ABC 中ABC ABC中'],
    ['/\%#=2abc/中/gI', '中ABC 中ABC ABC中'],
    ['/^\(.\)\(.*\)$/\2|\1/', 'bcABC|a bcABC|a BCabc|A'],
    ['/abc/\\n\&\\r/I', '\n&\rABC \n&\rABC ABC\n&\r']]
  SimpleMultiSearch \S\+
  execute 'SimpleMultiSubstitute ' .. rule
  assert_equal(expected, getline(1), rule)
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal('abcABC abcABC ABCabc', getline(1), rule)
endfor

set noignorecase
enew!
setline(1, 'ABCabc')
SimpleMultiSearch \S\+
autocmd OptionSet ignorecase throw 'A temporary case default must not fire an option event'
SimpleMultiSubstitute /[^A\C]/_/gi
assert_equal('A_Ca_c', getline(1))
assert_false(&ignorecase)
SimpleMultiSearch \S\+
assert_false(simplemulti#Substitute('/\(/x/i'))
assert_false(&ignorecase)
autocmd! OptionSet ignorecase
set ignorecase

enew!
setline(1, 'a/b a/b')
SimpleMultiSearch \S\+
SimpleMultiSubstitute /a\/b/c\/d/
assert_equal('c/d c/d', getline(1))
SimpleMultiSearch \S\+
SimpleMultiSubstitute #c/d#\\#
assert_equal('\ \', getline(1))
SimpleMultiSearch \S\+
SimpleMultiSubstitute /\\/dir/
assert_equal('dir dir', getline(1))
SimpleMultiSearch \S\+
SimpleMultiSubstitute /^/🗂 /
assert_equal('🗂 dir 🗂 dir', getline(1))

# Reject invalid fields, expression evaluation and command chaining before
# touching even the first selection. No-op edits preserve selection history.
enew!
setline(1, ['中', 'beta'])
SimpleMultiSearch \S\+
var before = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var undo_id = undotree().seq_cur
for bad in ['', 'abc', '//replace/', '/a/b', '/a/b/c', '/a/b/gg', '/a/b/iI', '/a/b/G',
    '/\(/x/', '/中\|\n/x/', '/\%V./x/', '/./\r/', '/./\n/', "/./a\nb/", "/./a\rb/",
    '/./&/g', '/missing/new/', '/\v%1l.|beta/x/', '/中/\=execute("let g:injected = 1")/']
  assert_false(simplemulti#Substitute(bad), bad)
endfor
SimpleMultiSubstitute /中/no/|let g:injected = 1
assert_false(exists('g:injected'))
setlocal readonly
assert_false(simplemulti#Substitute('/./x/'))
setlocal noreadonly nomodifiable
assert_false(simplemulti#Substitute('/./x/'))
setlocal modifiable undolevels=-1
assert_false(simplemulti#Substitute('/./x/'))
setlocal undolevels=1000
g:simplemulti_max_selections = 1
assert_false(simplemulti#Substitute('/./x/'))
g:simplemulti_max_selections = 1000
assert_equal(before, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanUndoSelection())
assert_equal(['中', 'beta'], getline(1, '$'))
assert_equal(tick, b:changedtick)
assert_equal(undo_id, undotree().seq_cur)
setline(2, 'edited')
assert_false(simplemulti#Substitute('/./x/'))
assert_equal(['中', 'edited'], getline(1, '$'))

enew!
set nomagic
setline(1, ['v.1', 'vA1'])
cursor(1, 1)
SimpleMultiBelow
before = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Substitute('/^/prefix/'))
assert_equal(before, simplemulti#SelectionSnapshot())
SimpleMultiClear
SimpleMultiSearch \S\+
assert_true(simplemulti#Substitute('/\%#=2V.1/v.2/i'))
assert_equal(['v.2', 'vA1'], getline(1, '$'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
