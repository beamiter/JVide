vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_persist_width = 0
g:simpletree_auto_follow = 0
g:simpletree_auto_refresh = 0
g:simpletree_use_watcher = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_mark_symbol = 'M'
runtime plugin/simpletree.vim

const ROOT = tempname()
const DIR = ROOT .. '/alpha'
const SUB = DIR .. '/sub'
const A = DIR .. '/first file.rs'
const B = DIR .. '/second.rs'
const C = SUB .. '/child.txt'
const D = ROOT .. '/beta/copy.rs'
const E = ROOT .. '/gamma/hidden.rs'
const TOP = ROOT .. '/top.txt'
const GONE = ROOT .. '/gone.txt'
const OUTSIDE = tempname()
for path in [A, B, C, D, E, TOP, GONE, OUTSIDE]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(path ==# A ? repeat(['test'], 120) : ['test'], path)
endfor
if has('unix')
  system('ln -s ' .. shellescape(A) .. ' ' .. shellescape(ROOT .. '/alias.txt'))
  assert_equal(0, v:shell_error)
endif

def Select(path: string)
  simpletree#OnRevealActive(path)
  for i in range(200)
    if simpletree#ExternalSelectedPath() ==# path && simpletree#TestGetState().loading_count == 0
      return
    endif
    sleep 20m
  endfor
  assert_equal(path, simpletree#ExternalSelectedPath())
enddef

def Stats(): dict<any>
  return simpletree#TestGetState().render_stats
enddef

def CheckAlpha(changed: number)
  var stats = Stats()
  assert_equal(1, stats.renders)
  assert_equal(changed, stats.last_changed_lines)
  if !has('win32') && !has('win32unix')
    assert_equal(0, stats.invalidations)
    assert_equal(2, stats.invalidated_subtrees, 'discard only alpha and root')
    assert_equal(2, stats.cache_misses)
    assert_equal(3, stats.cache_hits, 'reuse sub, beta and gamma')
  endif
enddef

execute 'edit ' .. fnameescape(A)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
Select(E)
Select(D)
Select(C)
Select(A)
sleep 80m
const PLAIN = getline(1, '$')
assert_match('MarkVisible', maparg('gA', 'n'))
assert_match('InvertVisible', maparg('gI', 'n'))

# Partial Visual selections fill the gaps first, then remove all their marks.
simpletree#OnMarkToggle()
Select(A)
SimpleTreeStats!
execute "normal vj\<Space>"
assert_equal([A, B], simpletree#ExternalMarkedPaths())
CheckAlpha(1)
Select(A)
SimpleTreeStats!
execute "normal vj\<Space>"
assert_equal([], simpletree#ExternalMarkedPaths())
CheckAlpha(2)
assert_equal(PLAIN, getline(1, '$'))

# Root rows stay out of every selection, even on a whole-tree round trip.
cursor(1, 1)
normal gm
assert_equal([], simpletree#ExternalMarkedPaths())
execute "normal vG\<Space>"
assert_equal(-1, index(simpletree#ExternalMarkedPaths(), ROOT))
assert_equal(line('$') - 1, simpletree#MarkedCount())
cursor(1, 1)
execute "normal vG\<Space>"
assert_equal([], simpletree#ExternalMarkedPaths())
assert_equal(PLAIN, getline(1, '$'))

# Expanded siblings include directory rows, never their children.
Select(B)
SimpleTreeStats!
normal gm
assert_equal([A, B, SUB], simpletree#ExternalMarkedPaths())
CheckAlpha(3)
SimpleTreeStats!
normal gm
assert_equal(0, Stats().renders)
normal gM
CheckAlpha(3)
assert_equal(PLAIN, getline(1, '$'))

# Imports only invalidate a branch that actually gained a mark.
Select(D)
simpletree#OnMarkToggle()
win_gotoid(EDITOR)
setqflist([], ' ', {items: mapnew([A, A, D, OUTSIDE], (_, path) => ({filename: path, lnum: 1}))})
setloclist(0, [], ' ', {items: [{filename: B, lnum: 1}]})
SimpleTreeStats!
SimpleTreeMarkQuickfix
assert_equal([A, D], simpletree#ExternalMarkedPaths())
CheckAlpha(1)
SimpleTreeStats!
SimpleTreeMarkQuickfix
assert_equal(0, Stats().renders)
SimpleTreeMarkQuickfix!
assert_equal([A, B, D], simpletree#ExternalMarkedPaths())
CheckAlpha(1)
assert_equal(EDITOR, win_getid())
SimpleTreeMarkClear

# A collapsed cached file, a directory and filtered-out paths retain marks.
win_gotoid(TREE)
Select(E)
simpletree#OnMarkToggle()
Select(E)
simpletree#OnCollapse()
Select(DIR)
simpletree#OnMarkToggle()
Select(D)
simpletree#OnMarkToggle()
SimpleTreeFilterQuickfix
Select(A)
normal gI
assert_equal([DIR, A, E], simpletree#ExternalMarkedPaths())
assert_equal(A, simpletree#ExternalSelectedPath())
normal gA
assert_equal([DIR, A, D, E], simpletree#ExternalMarkedPaths())
SimpleTreeStats!
SimpleTreeMarkVisible
assert_equal(0, Stats().renders)
SimpleTreeMarkVisible!
assert_equal([DIR, E], simpletree#ExternalMarkedPaths())
assert_equal('quickfix', simpletree#FilterSource())
SimpleTreeClearFilter
SimpleTreeMarkClear
Select(E)
assert_notmatch(' M$', getline('.'), 'clearing a hidden mark must invalidate its cached row')
simpletree#OnCollapse()

# Check every displayed branch and revalidate stale rows against disk.
assert_equal(0, delete(GONE))
SimpleTreeSortReverse
win_gotoid(EDITOR)
cursor(80, 3)
normal! zt
const VIEW = winsaveview()
assert_true(VIEW.topline > 1)
SimpleTreeMarkVisible
assert_equal(EDITOR, win_getid())
assert_equal(VIEW, winsaveview(), 'keep the editor cursor and scroll position')
assert_equal([A, B, C, D, TOP], simpletree#ExternalMarkedPaths())
assert_equal(4, len(getqflist()))
tabnew
SimpleTreeMarkVisible!
assert_equal([A, B, C, D, TOP], simpletree#ExternalMarkedPaths(), 'no tree in this tab')
tabclose
win_gotoid(TREE)
const MARKED = getline(1, '$')
simpletree#TestSetRenderCache(false)
Select(A)
assert_equal(MARKED, getline(1, '$'))
SimpleTreeMarkVisible!
assert_equal([], simpletree#ExternalMarkedPaths())
if has('unix')
  # A cached ordinary file can now be reached through an escaping parent.
  # The leaf still looks readable and must be skipped on both operations.
  var outside_dir = tempname()
  var parent = fnamemodify(D, ':h')
  assert_equal(0, rename(parent, outside_dir))
  system('ln -s ' .. shellescape(outside_dir) .. ' ' .. shellescape(parent))
  assert_equal(0, v:shell_error)
  assert_true(filereadable(D))
  SimpleTreeMarkVisible
  assert_equal([A, B, C, TOP], simpletree#ExternalMarkedPaths())
  SimpleTreeMarkVisible!
  assert_equal([], simpletree#ExternalMarkedPaths())
endif
SimpleTreeClose
SimpleTreeMarkVisible
assert_equal([], simpletree#ExternalMarkedPaths())
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-batch-errors.log')
  cquit 1
endif
qa!
