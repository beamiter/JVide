vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_bookmarks_file = tempname() .. '/bookmarks.json'
g:simpletree_persist_width = 0
g:simpletree_auto_refresh = 0
g:simpletree_auto_follow = 0
g:simpletree_use_watcher = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_filter_mode = 'loaded'
g:simpletree_width = 28
g:simpletree_fit_names = 1
g:simpletree_columns = ['size']
g:simpletree_mark_symbol = 'M'
g:simpletree_bookmark_symbol = 'B'
g:simpletree_modified_symbol = '*'
runtime plugin/simpletree.vim

const ROOT = tempname()
const LEFT = ROOT .. '/alpha/a very long name with spaces.txt'
const RIGHT = ROOT .. '/beta/right.txt'
const TAIL = ROOT .. '/tail.txt'
for path in [LEFT, RIGHT, TAIL, ROOT .. '/other.txt']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['file'], path)
endfor
# Keep marks sparse before filtering and put the last row beyond line nine.
for i in range(8)
  writefile(['pad'], ROOT .. '/padding' .. i .. '.txt')
endfor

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

def CheckPartialRender(epoch: number)
  var stats = Stats()
  assert_equal(1, stats.last_changed_lines)
  if !has('win32') && !has('win32unix')
    assert_equal(epoch, stats.epoch)
    assert_equal(2, stats.invalidated_subtrees, 'only alpha and the root contain this row')
    assert_equal(2, stats.cache_misses)
    assert_equal(1, stats.cache_hits, 'beta must reuse its slice')
  endif
enddef

execute 'edit ' .. fnameescape(LEFT)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
Select(RIGHT)
Select(LEFT)
sleep 80m
const EPOCH = Stats().epoch
const LEFT_ROW = line('.')
const PLAIN = getline('.')

# A single badge can change truncation, alignment and highlights on the row.
SimpleTreeStats!
simpletree#OnMarkToggle()
assert_match(' M$', getline(LEFT_ROW))
CheckPartialRender(EPOCH)
normal [m
assert_equal(LEFT, simpletree#ExternalSelectedPath())
SimpleTreeStats!
normal m
assert_match(' B M$', getline('.'))
CheckPartialRender(EPOCH)
SimpleTreeStats!
win_gotoid(EDITOR)
setline(1, 'unsaved')
simpletree#UpdateDecorations()
for i in range(200)
  if Stats().renders > 0
    break
  endif
  sleep 20m
endfor
win_gotoid(TREE)
assert_match(' \* B M$', getline(LEFT_ROW))
CheckPartialRender(EPOCH)
const DECORATED = getline(1, '$')
simpletree#TestSetRenderCache(false)
Select(LEFT)
assert_equal(DECORATED, getline(1, '$'))
simpletree#TestSetRenderCache(true)
Select(LEFT)

Select(RIGHT)
simpletree#OnMarkToggle()
Select(TAIL)
normal m
simpletree#OnMarkToggle()
const MARKS = simpletree#ExternalMarkedPaths()
assert_equal([LEFT, RIGHT, TAIL], MARKS)
const RENDERS = Stats().renders
normal ]m
assert_equal(LEFT, simpletree#ExternalSelectedPath())
normal 2]m
assert_equal(TAIL, simpletree#ExternalSelectedPath())
normal 7[m
assert_equal(RIGHT, simpletree#ExternalSelectedPath())
# Without auto-follow, opening a file changes the active path independently
# of the tree cursor. A jump must keep the active-file match on the editor.
const RIGHT_ROW = line('.')
simpletree#OnEnter()
assert_equal(RIGHT, expand('%:p'))
win_gotoid(TREE)
normal [b
assert_equal(LEFT, simpletree#ExternalSelectedPath())
var active = filter(getmatches(TREE), (_, m) => m.group ==# 'SimpleTreeActiveFile')
assert_equal([[RIGHT_ROW]], mapnew(active, (_, m) => m.pos1))
normal 3]b
assert_equal(TAIL, simpletree#ExternalSelectedPath())
assert_equal(RENDERS, Stats().renders)

# Reverse order puts beta first. Collapsing it must skip only its child.
SimpleTreeSortReverse
cursor(1, 1)
normal ]m
assert_equal(RIGHT, simpletree#ExternalSelectedPath())
simpletree#OnCollapse()
normal ]m
assert_equal(LEFT, simpletree#ExternalSelectedPath())
normal [m
assert_equal(TAIL, simpletree#ExternalSelectedPath())
simpletree#TestSetFilter('tail')
cursor(1, 1)
normal [m
assert_equal(TAIL, simpletree#ExternalSelectedPath())
simpletree#TestSetFilter('other')
cursor(1, 1)
normal ]m
assert_equal(ROOT, simpletree#ExternalSelectedPath())
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
SimpleTreeClearFilter
Select(RIGHT)
assert_match(' M$', getline('.'))

# A hidden, cached listing must not restore a stale modified mark.
Select(LEFT)
simpletree#OnCollapse()
win_gotoid(EDITOR)
execute 'buffer ' .. bufnr(LEFT)
setlocal nomodified
simpletree#UpdateDecorations()
win_gotoid(TREE)
simpletree#OnExpand()
assert_equal(LEFT, simpletree#ExternalSelectedPath())
assert_match(' B M$', getline('.'))
normal m
simpletree#OnMarkToggle()
Select(LEFT)
assert_equal(PLAIN, getline('.'))
assert_equal([RIGHT, TAIL], simpletree#ExternalMarkedPaths())
SimpleTreeMarkClear
simpletree#OnCollapse()
simpletree#OnMarkToggle()
const COLLAPSED = Stats().renders
cursor(1, 1)
normal ]m
assert_equal(ROOT .. '/alpha', simpletree#ExternalSelectedPath())
assert_equal(COLLAPSED, Stats().renders)
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-navigation-errors.log')
  cquit 1
endif
qa!
