vim9script

set nocompatible encoding=utf-8 nomore ignorecase smartcase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
@/ = 'unchanged'
setreg('"', 'keep this')

# Case belongs to each original match, even on the same line. Other
# occurrences, spacing, search history and the unnamed register survive.
const TEXT = ['HTTP http Http hTtP', '  http HTTP', 'http']
setline(1, TEXT)
&l:undolevels = &l:undolevels
:1,2SimpleMultiSearch http
SimpleMultiReplace! tArget
assert_equal(['TARGET target Target tArget', '  target TARGET', 'http'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_equal('keep this', getreg('"'))
assert_equal('unchanged', @/)
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(TEXT, getline(1, '$'))

# Plain replacement remains literal, even for a leading exclamation mark.
:1SimpleMultiSearch http
SimpleMultiReplace !MiXeD
assert_equal('!MiXeD !MiXeD !MiXeD !MiXeD', getline(1))
silent undo
doautocmd <nomodeline> TextChanged

# Check the live preview before input() closes. Clearing the answer and
# a case-adjusted no-op keep the reviewed ranges available for retry.
:1SimpleMultiSearch http
const PRIOR = simplemulti#SelectionSnapshot()
const TICK = b:changedtick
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
autocmd CmdlineLeave * Capture()
# In Ex mode input() ignores Escape and EOF skips all later assertions.
feedkeys(":SimpleMultiReplace!\<CR>gEt\<C-U>\<CR>", 'xt')
feedkeys(":SimpleMultiReplace!\<CR>\<CR>", 'xt')
SimpleMultiReplace! hTtP
setlocal readonly
SimpleMultiReplace! blocked
setlocal noreadonly
simplemulti#Edit('replace!', "multi\nline")
assert_equal(TICK, b:changedtick)
assert_equal(PRIOR, simplemulti#SelectionSnapshot())
assert_equal(TEXT, getline(1, '$'))
feedkeys(":SimpleMultiReplace!\<CR>gEt\<CR>", 'xt')
autocmd! CmdlineLeave
assert_equal('GET get Get gEt', getline(1))
assert_equal(['1 - ' .. TEXT[0], '1 + ' .. getline(1)], preview)
assert_equal([], popup_list())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(TEXT, getline(1, '$'))

# Prefixes remain literal. U+017F changes byte width when capitalized.
enew!
setline(1, ['__Été 2ÖL 中cat 123 中文 iPhone A', "E\u0301cho äbC"])
SimpleMultiSearch \S\+
SimpleMultiReplace! 2_ſTaR
assert_equal(['2_Star 2_STAR 2_ſtar 2_ſTaR 2_ſTaR 2_ſTaR 2_STAR', '2_Star 2_ſTaR'], getline(1, '$'))

# Adjacent ranges arrive in reverse order, and a replacement containing
# only uncased characters must still replace all of them.
enew!
setline(1, 'ABCdefAbc')
const RANGES = [{lnum: 1, col: 7, length: 3}, {lnum: 1, col: 4, length: 3},
  {lnum: 1, col: 1, length: 3}]
assert_true(simplemulti#SelectRanges(RANGES))
SimpleMultiReplace! hé
assert_equal('HÉhéHé', getline(1))
SimpleMultiSearch \ché
SimpleMultiReplace! 你好
assert_equal('你好你好你好', getline(1))

# Insertion-only cursors have no source casing. Stale ranges must never
# be interpreted against the new contents.
enew!
setline(1, ['abc', 'ABC'])
cursor(1, 1)
SimpleMultiBelow
SimpleMultiReplace! iD
assert_equal(['iDabc', 'iDABC'], getline(1, '$'))
SimpleMultiSearch abc
setline(2, 'changed')
SimpleMultiReplace! test
assert_equal(['iDabc', 'changed'], getline(1, '$'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
