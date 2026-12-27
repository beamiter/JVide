vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_bookmarks_file = tempname()
g:simpletree_show_bookmarks = 0
g:simpletree_persist_width = 0
g:simpletree_auto_refresh = 0
g:simpletree_auto_follow = 0
g:simpletree_use_watcher = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_filter_mode = 'daemon'
runtime plugin/simpletree.vim

const ROOT = tempname()
const CWD = ROOT .. '-other'
const LIST = CWD .. '/list'
const A = ROOT .. '/src/deep/字 file'
const B = ROOT .. '/other/file'
const C = ROOT .. '/manual.txt'
const DIR = ROOT .. '/group'
const CHILD = DIR .. '/child'
for path in [A, B, C, CHILD, CWD .. '/other/file']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['test'], path)
endfor
writefile([json_encode([B, DIR])], g:simpletree_bookmarks_file)
g:events = []
augroup CombineEvents
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:events, copy(g:simpletree_event))
augroup END

def Check(source: string, files: list<string>, count: number = -1)
  var expected = sort(copy(files))
  for i in range(200)
    if !simpletree#GitFilterPending() && simpletree#TestGetState().loading_count == 0
        && sort(keys(simpletree#MarkPatternView())) ==# expected
      break
    endif
    sleep 10m
  endfor
  assert_equal(expected, sort(keys(simpletree#MarkPatternView())), source)
  assert_equal(source, simpletree#FilterSource())
  assert_equal({source: source, count: count < 0 ? len(files) : count, query: ''}, g:events[-1])
enddef

def Snapshot(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), argv(), getqflist({changedtick: 0}),
    getloclist(0, {changedtick: 0}), getreginfo('r'), simpletree#ExternalMarkedPaths(),
    simpletree#CanUndoMarks(), simpletree#CanRedoMarks()]
enddef

execute 'edit ' .. fnameescape(C)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
for i in range(200)
  if simpletree#TestGetState().loading_count == 0 && search('manual.txt', 'cnw') > 0
    break
  endif
  sleep 10m
endfor
assert_false(simpletree#CanFilterBack())
assert_false(simpletree#CanFilterForward())
assert_true(simpletree#MarkPaths([DIR, A]))
assert_true(simpletree#MarkPaths([B]))
normal gU
cursor(1, 1)
simpletree#OnCollapse()
assert_equal(1, line('$'))
win_gotoid(EDITOR)
win_execute(TREE, 'noautocmd vertical resize 25')
assert_equal(['union', 'intersect', 'subtract', 'xor'],
  getcompletion('SimpleTreeFilterCombine ', 'cmdline'))
assert_equal(['subtract'], getcompletion('SimpleTreeFilterCombine su', 'cmdline'))
assert_false(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('union'))
const INITIAL = simpletree#FilterRevision()

# Original file and register values can disappear or change. Ancestors
# are for rendering only, even when listed as explicit paths elsewhere.
execute 'lcd ' .. fnameescape(CWD)
writefile(['src/deep/字 file', 'other/file', 'group/'], LIST)
SimpleTreeFilterFile list
Check('file', [A, B], 3)
assert_false(simpletree#CanCombineFilters())
setreg('r', [B, C, CHILD, B], 'V')
SimpleTreeFilterRegister r
Check('register', [B, C, CHILD])
const PAIR = simpletree#FilterRevision()
assert_true(PAIR > INITIAL)
SimpleTreeFilterRegister r
assert_equal(PAIR, simpletree#FilterRevision())
assert_true(simpletree#CanCombineFilters())
delete(LIST)
setreg('r', A)
const BEFORE = Snapshot()
SimpleTreeFilterCombine union
Check('union', [A, B, C, CHILD], 5)
const COMBINED = simpletree#FilterRevision()
assert_true(COMBINED > PAIR)
assert_true(simpletree#CanCombineFilters())
SimpleTreeFilterBack
Check('register', [B, C, CHILD])
const BACK = simpletree#FilterRevision()
assert_true(BACK > COMBINED)
const EVENTS = len(g:events)
assert_false(simpletree#CombineFilters('unknown'))
g:simpletree_filter_max_results = 3
assert_false(simpletree#CombineFilters('union'))
g:simpletree_filter_max_results = 2
assert_false(simpletree#CombineFilters('intersect'))
g:simpletree_filter_max_results = 500

# Both inputs must still be valid, including paths omitted by the chosen
# operation. Reject replacements and do not prune either history branch.
delete(A)
assert_false(simpletree#CombineFilters('intersect'))
mkdir(A)
assert_false(simpletree#CombineFilters('union'))
delete(A, 'd')
writefile(['restored'], A)
if has('unix')
  assert_equal(0, rename(B, B .. '-orig'))
  system('ln -s ' .. shellescape(CWD .. '/other/file') .. ' ' .. shellescape(B))
  assert_equal(0, v:shell_error)
  assert_false(simpletree#CombineFilters('subtract'))
  delete(B)
  assert_equal(0, rename(B .. '-orig', B))
endif
assert_equal(EVENTS, len(g:events))
assert_equal(BACK, simpletree#FilterRevision())
assert_equal(BEFORE, Snapshot())
SimpleTreeFilterForward
Check('union', [A, B, C, CHILD], 5)
SimpleTreeFilterBack
SimpleTreeFilterCombine intersect
Check('intersect', [B])
assert_false(simpletree#CanFilterForward())
SimpleTreeFilterBack
SimpleTreeFilterCombine subtract
Check('subtract', [A], 2)
assert_match('group', join(getbufline(winbufnr(TREE), 1, '$')))
SimpleTreeFilterBack
assert_true(simpletree#CombineFilters('xor'))
Check('xor', [A, C, CHILD], 4)
assert_true(simpletree#CombineFilters('subtract'))
Check('subtract', [B])
assert_equal(BEFORE, Snapshot())
win_gotoid(TREE)
g:simpletree_terminal_ui = 1
assert_match('差集:1', simpletree#StatusLine())
normal [F
Check('xor', [A, C, CHILD], 4)
assert_match('对称差:4', simpletree#StatusLine())
const ACTIVE = simpletree#FilterRevision()
normal gF
assert_true(simpletree#FilterRevision() > ACTIVE)
assert_equal(1, line('$'))
assert_false(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('intersect'))
win_gotoid(EDITOR)

# Unfiltered history entries remain navigable but are never operands.
# Temporary name filters and tabs without the tree are not comparable.
assert_true(simpletree#FilterPaths([B]))
assert_true(simpletree#CanCombineFilters())
# The nearest operand is xor (four paths), behind an unfiltered view.
# A lower limit must not fall back to the older three-path register.
const LIMITED = simpletree#FilterRevision()
g:simpletree_filter_max_results = 3
assert_true(simpletree#CanMarkFilter())
assert_false(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('union'))
assert_equal(LIMITED, simpletree#FilterRevision())
g:simpletree_filter_max_results = 500
assert_true(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('intersect'))
SimpleTreeFilterBack
Check('', [])
SimpleTreeFilterForward
simpletree#TestSetFilter('manual')
assert_false(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('union'))
SimpleTreeFilterBack
tabnew
assert_false(simpletree#CanCombineFilters())
assert_false(simpletree#CombineFilters('subtract'))
tabclose
assert_true(simpletree#CombineFilters('union'))
Check('union', [A, B, C, CHILD], 5)

# Changes to marks, bookmarks or result lists never change the operands.
SimpleTreeFilterMarked
SimpleTreeFilterBookmarks
SimpleTreeMarkClear
SimpleTreeFilterCombine intersect
Check('intersect', [], 1)
assert_match('group', join(getbufline(winbufnr(TREE), 1, '$')))
assert_equal([], simpletree#ExternalMarkedPaths())
setqflist([], ' ', {items: [{filename: A, lnum: 1}, {filename: B, lnum: 1}]})
SimpleTreeFilterQuickfix
const FIRST_LIST = simpletree#FilterRevision()
SimpleTreeFilterQuickfix
assert_equal(FIRST_LIST, simpletree#FilterRevision())
setqflist([], ' ', {items: [{filename: A, lnum: 1}, {filename: C, lnum: 1}]})
SimpleTreeFilterQuickfix
assert_true(simpletree#FilterRevision() > FIRST_LIST)
execute 'argadd ' .. fnameescape(C)
SimpleTreeFilterArgs
setqflist([])
argdelete *
SimpleTreeFilterCombine subtract
Check('subtract', [A])
assert_equal([], getqflist())
assert_equal([], argv())

if has('unix')
  var bin = tempname()
  mkdir(bin)
  var previous = $PATH
  $PATH = bin .. ':' .. $PATH
  writefile(['#!/bin/sh', 'exec sleep 2'], bin .. '/git')
  setfperm(bin .. '/git', 'rwxr-xr-x')
  SimpleTreeFilterGit
  assert_true(simpletree#GitFilterPending())
  assert_false(simpletree#CanCombineFilters())
  assert_false(simpletree#CombineFilters('union'))
  assert_true(simpletree#GitFilterPending())
  writefile(['#!/bin/sh', 'echo "M  manual.txt"'], bin .. '/git-new')
  setfperm(bin .. '/git-new', 'rwxr-xr-x')
  rename(bin .. '/git-new', bin .. '/git')
  SimpleTreeFilterGit!
  Check('staged', [C])
  delete(bin .. '/git')
  SimpleTreeFilterCombine union
  Check('union', [A, C])
  $PATH = previous
endif

const REBOUND = simpletree#FilterRevision()
assert_true(simpletree#ExternalSetRoot(CWD))
const RESET = simpletree#FilterRevision()
assert_true(RESET > REBOUND)
assert_false(simpletree#CanCombineFilters())
SimpleTreeClose
assert_true(simpletree#FilterRevision() > RESET)
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-combine-errors.log')
  cquit 1
endif
qa!
