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
for path in [A, B, C, DIR .. '/child', CWD .. '/other/file']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['test'], path)
endfor
writefile([json_encode([B, DIR])], g:simpletree_bookmarks_file)
g:events = []
augroup HistoryEvents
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
execute 'argadd ' .. fnameescape(B)
assert_true(simpletree#FilterPaths([A, A]))
SimpleTreeFilterArgs
writefile([A, B], LIST)
execute 'SimpleTreeFilterFile! ' .. fnameescape(LIST)
setreg('r', 'other/file')
SimpleTreeFilterRegister r
win_gotoid(TREE)
normal gF
assert_equal(1, line('$'))
assert_false(simpletree#CanFilterForward())

# Change every source, the working directory and the explicit intersection.
setreg('r', C)
delete(LIST)
argdelete *
execute 'argadd ' .. fnameescape(C)
normal gR
normal [F
Check('register', [B])
normal [F
Check('file-marked', [A])
normal ]F
Check('register', [B])
normal gU
win_gotoid(EDITOR)
execute 'lcd ' .. fnameescape(CWD)
const BEFORE = Snapshot()
SimpleTreeFilterBack
Check('file-marked', [A])
SimpleTreeFilterBack
Check('args', [B])
SimpleTreeFilterBack
Check('paths', [A])
SimpleTreeFilterBack
Check('', [])
assert_false(simpletree#CanFilterBack())
assert_true(simpletree#CanFilterForward())
SimpleTreeFilterForward
Check('paths', [A])
const EVENTS = len(g:events)
assert_true(simpletree#FilterPaths([A]))
assert_false(simpletree#FilterPaths([B, CWD .. '/other/file']))
assert_equal(EVENTS, len(g:events))
SimpleTreeFilterForward
Check('args', [B])
assert_equal(BEFORE, Snapshot())
assert_true(simpletree#CanRedoMarks())
assert_true(simpletree#FilterPaths([C]))
assert_false(simpletree#CanFilterForward())

# Result lists, bookmarks, and marks are snapshots too. A name search is
# transient and navigating away must invalidate its async callbacks.
setqflist([], ' ', {items: [{filename: A, lnum: 1}]})
setloclist(0, [], ' ', {items: [{filename: B, lnum: 1}]})
SimpleTreeFilterQuickfix
SimpleTreeFilterQuickfix!
SimpleTreeFilterMarked
SimpleTreeFilterBookmarks
setqflist([])
setloclist(0, [])
SimpleTreeMarkClear
simpletree#TestSetFilter('manual')
SimpleTreeFilterBack
sleep 60m
Check('bookmarks', [B], 2)
assert_false(simpletree#CanFilterForward())
SimpleTreeFilterBack
Check('marked', [A], 2)
assert_match('group', join(getbufline(winbufnr(TREE), 1, '$')))
SimpleTreeFilterBack
Check('location', [B])
SimpleTreeFilterBack
Check('quickfix', [A])
assert_equal([], simpletree#ExternalMarkedPaths())
assert_equal([], getqflist())
assert_equal([], getloclist(0))

# Skip and discard entire invalid snapshots, including one whose hit count
# now exceeds the configured limit. Never publish partial results.
assert_true(simpletree#FilterPaths([A]))
assert_true(simpletree#FilterPaths([B, C]))
assert_true(simpletree#FilterPaths([C]))
delete(B)
SimpleTreeFilterBack
Check('paths', [A])
writefile(['again'], B)
SimpleTreeFilterForward
Check('paths', [C])
assert_true(simpletree#FilterPaths([A, B]))
assert_true(simpletree#FilterPaths([B]))
g:simpletree_filter_max_results = 1
SimpleTreeFilterBack
Check('paths', [C])
SimpleTreeFilterForward
Check('paths', [B])
g:simpletree_filter_max_results = 500

# A listener branching during navigation owns the final history position.
assert_true(simpletree#FilterPaths([C]))
autocmd User SimpleTreeFilterChanged ++once SimpleTreeClearFilter
assert_false(simpletree#FilterBack())
assert_equal('', simpletree#FilterSource())
assert_false(simpletree#CanFilterForward())
SimpleTreeFilterBack
Check('paths', [B])

if has('unix')
  # Repeated successful Git queries keep a forward branch. History never
  # launches Git again and a late job cannot replace a restored snapshot.
  var bin = tempname()
  mkdir(bin)
  var previous = $PATH
  $PATH = bin .. ':' .. $PATH
  writefile(['#!/bin/sh', 'echo " M manual.txt"'], bin .. '/git')
  setfperm(bin .. '/git', 'rwxr-xr-x')
  SimpleTreeFilterGit
  Check('git', [C])
  assert_true(simpletree#FilterPaths([A]))
  SimpleTreeFilterBack
  Check('git', [C])
  SimpleTreeFilterGit
  Check('git', [C])
  assert_true(simpletree#CanFilterForward())
  writefile(['#!/bin/sh', 'exec sleep 2'], bin .. '/git')
  SimpleTreeFilterGit
  assert_true(simpletree#GitFilterPending())
  SimpleTreeFilterForward
  assert_false(simpletree#GitFilterPending())
  Check('paths', [A])
  SimpleTreeFilterGit!
  SimpleTreeFilterBack
  assert_false(simpletree#GitFilterPending())
  Check('git', [C])
  SimpleTreeFilterBack
  Check('paths', [B])
  $PATH = previous
endif

# Bounded views and branching from a cleared view.
for i in range(35)
  assert_true(simpletree#FilterPaths([i % 2 == 0 ? A : B]))
endfor
for i in range(31)
  assert_true(simpletree#FilterBack(), string(i))
endfor
assert_false(simpletree#CanFilterBack())
assert_true(simpletree#CanFilterForward())
SimpleTreeClearFilter
assert_false(simpletree#CanFilterForward())
tabnew
assert_false(simpletree#CanFilterBack())
assert_false(simpletree#FilterBack())
execute 'SimpleTree ' .. fnameescape(ROOT)
assert_true(simpletree#CanFilterBack())
SimpleTreeFilterBack
Check('paths', [B])
tabclose
assert_true(simpletree#CanFilterForward())
assert_true(simpletree#ExternalSetRoot(ROOT))
assert_false(simpletree#CanFilterBack())
assert_false(simpletree#CanFilterForward())
assert_true(simpletree#FilterPaths([A]))
assert_true(simpletree#ExternalSetRoot(CWD))
assert_false(simpletree#CanFilterBack())
assert_false(simpletree#CanFilterForward())
assert_true(simpletree#FilterPaths([CWD .. '/other/file']))
SimpleTreeClearFilter
assert_true(simpletree#CanFilterBack())
SimpleTreeClose
nnoremap [F <Nop>
nnoremap ]Fx <Nop>
execute 'SimpleTree ' .. fnameescape(CWD)
assert_equal('<Nop>', maparg('[F', 'n'))
assert_equal('', maparg(']F', 'n'))
assert_false(simpletree#CanFilterBack())
assert_false(simpletree#CanFilterForward())
SimpleTreeClose

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-history-errors.log')
  cquit 1
endif
qa!
