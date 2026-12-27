vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_persist_width = 0
g:simpletree_auto_refresh = 0
g:simpletree_auto_follow = 0
g:simpletree_use_watcher = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_hide_dotfiles = 0
g:simpletree_filter_mode = 'daemon'
runtime plugin/simpletree.vim

const ROOT = tempname()
const OTHER = ROOT .. '-other'
const A = ROOT .. '/src/deep/字 file'
const B = ROOT .. '/manual.txt'
const C = ROOT .. '/other.txt'
const HIDDEN = ROOT .. '/.hidden'
const DIR = ROOT .. '/group'
const CHILD = DIR .. '/child'
for path in [A, B, C, HIDDEN, CHILD, OTHER .. '/manual.txt']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['original'], path)
endfor
const BASE = [A, B, CHILD]
const SAVED = [DIR, HIDDEN, A]
def Marks(expected: list<string>)
  assert_equal(sort(copy(expected)), simpletree#ExternalMarkedPaths())
enddef

def View(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), argv(), getqflist({changedtick: 0}),
    getreginfo('"'), getreginfo('r'), @/, simpletree#FilterSource(), simpletree#FilterRevision(),
    simpletree#CanFilterForward(), simpletree#CanFilterBack(), simpletree#ExternalSelectedPath()]
enddef

def Check(mode: string, expected: list<string>)
  var view = View()
  var revision = simpletree#MarkRevision()
  execute 'SimpleTreeMarkFilter ' .. mode
  Marks(expected)
  assert_true(simpletree#MarkRevision() > revision)
  assert_equal(view, View())
  SimpleTreeMarkUndo
  Marks(BASE)
  SimpleTreeMarkRedo
  Marks(expected)
  SimpleTreeMarkUndo
  Marks(BASE)
  assert_equal(view, View())
enddef

assert_equal(['add', 'replace', 'intersect', 'subtract', 'xor'],
  getcompletion('SimpleTreeMarkFilter ', 'cmdline'))
assert_equal(['replace'], getcompletion('SimpleTreeMarkFilter re', 'cmdline'))
assert_false(simpletree#CanMarkFilter())
assert_false(simpletree#MarkFilter())
execute 'edit ' .. fnameescape(B)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
assert_false(simpletree#MarkFilter('replace'))
assert_true(simpletree#MarkPaths(BASE))
setreg('r', SAVED + [A], 'V')
SimpleTreeFilterRegister r
assert_true(simpletree#CanMarkFilter())
normal H
for i in range(200)
  if simpletree#TestGetState().loading_count == 0 && keys(simpletree#MarkPatternView()) ==# [A]
    break
  endif
  sleep 10m
endfor
assert_equal([A], keys(simpletree#MarkPatternView()))
assert_match('group', join(getline(1, '$')))
assert_notmatch('hidden', join(getline(1, '$')))
setreg('r', C)
win_gotoid(EDITOR)
execute 'lcd ' .. fnameescape(OTHER)
execute 'argadd ' .. fnameescape(C)
setqflist([], ' ', {items: [{filename: B, lnum: 1}]})
setreg('"', 'unchanged')
@/ = 'old pattern'
win_execute(TREE, 'noautocmd vertical resize 29')

# Only the saved paths participate, including a now-hidden file. The group
# does not include its child, and src/ and deep/ are structural rows.
Check('', BASE + [HIDDEN, DIR])
Check('replace', SAVED)
Check('intersect', [A])
Check('subtract', [B, CHILD])
Check('xor', [B, CHILD, HIDDEN, DIR])

# A stale path rejects the whole action, even if it would not be marked.
# Neither failure nor a no-op invalidates redo or the menu version.
const REV = simpletree#MarkRevision()
const BEFORE = View()
assert_false(simpletree#MarkFilter('invalid'))
g:simpletree_filter_max_results = 2
assert_false(simpletree#CanMarkFilter())
assert_false(simpletree#MarkFilter())
g:simpletree_filter_max_results = 500
delete(HIDDEN)
assert_false(simpletree#MarkFilter('intersect'))
mkdir(HIDDEN)
assert_false(simpletree#MarkFilter('add'))
delete(HIDDEN, 'd')
writefile(['new'], HIDDEN)
rename(DIR, DIR .. '-orig')
writefile(['changed'], DIR)
assert_false(simpletree#MarkFilter('replace'))
delete(DIR)
rename(DIR .. '-orig', DIR)
assert_equal(REV, simpletree#MarkRevision())
assert_true(simpletree#CanRedoMarks())
assert_equal(BEFORE, View())
Marks(BASE)

# Do not drop a missing outside mark that cannot be restored by undo.
delete(B)
assert_false(simpletree#MarkFilter('replace'))
assert_equal(REV, simpletree#MarkRevision())
assert_true(simpletree#CanRedoMarks())
writefile(['original'], B)

SimpleTreeMarkFilter add
SimpleTreeMarkFilter replace
SimpleTreeMarkUndo
const UNCHANGED = simpletree#MarkRevision()
assert_true(simpletree#MarkFilter())
assert_true(simpletree#CanRedoMarks())
assert_equal(UNCHANGED, simpletree#MarkRevision())
assert_true(simpletree#FilterPaths([C]))
assert_true(simpletree#MarkRedo())
Marks(SAVED)
assert_equal('paths', simpletree#FilterSource())
win_gotoid(TREE)
normal [F
assert_true(simpletree#CanFilterForward())
normal gU
normal gU
Marks(BASE)

# Neither a changed type nor a symlink replacement may transfer an old
# selection to the wrong node on replay. A refused step remains retryable.
SimpleTreeMarkFilter replace
assert_true(simpletree#CanFilterForward())
normal gU
Marks(BASE)
const UNDO_REV = simpletree#MarkRevision()
delete(HIDDEN)
mkdir(HIDDEN)
assert_false(simpletree#MarkRedo())
assert_equal(UNDO_REV, simpletree#MarkRevision())
Marks(BASE)
delete(HIDDEN, 'd')
writefile(['restored'], HIDDEN)
normal gR
Marks(SAVED)
assert_true(simpletree#MarkRevision() > UNDO_REV)
if has('unix')
  rename(B, B .. '-orig')
  system('ln -s ' .. shellescape(OTHER .. '/manual.txt') .. ' ' .. shellescape(B))
  assert_equal(0, v:shell_error)
  assert_false(simpletree#MarkUndo())
  Marks(SAVED)
  delete(B)
  rename(B .. '-orig', B)
endif
normal gU
Marks(BASE)
delete(HIDDEN)
SimpleTreeRefresh
normal gR
Marks([DIR, A])
normal gU
Marks(BASE)

# Clear, temporary name search, another tab and pending Git do not select
# an implicit fallback. A combined snapshot works like any other source.
normal gF
assert_false(simpletree#MarkFilter('replace'))
simpletree#TestSetFilter('manual')
assert_false(simpletree#MarkFilter('replace'))
assert_true(simpletree#FilterPaths([A, C]))
assert_true(simpletree#FilterPaths([B, C]))
assert_true(simpletree#CombineFilters('xor'))
tabnew
assert_false(simpletree#CanMarkFilter())
assert_false(simpletree#MarkFilter('xor'))
tabclose
if has('unix')
  var bin = tempname()
  mkdir(bin)
  writefile(['#!/bin/sh', 'exec sleep 2'], bin .. '/git')
  setfperm(bin .. '/git', 'rwxr-xr-x')
  var previous = $PATH
  $PATH = bin .. ':' .. $PATH
  SimpleTreeFilterGit
  $PATH = previous
  assert_true(simpletree#GitFilterPending())
  assert_false(simpletree#MarkFilter())
  assert_true(simpletree#GitFilterPending())
  SimpleTreeFilterBack
  SimpleTreeFilterForward
endif
Marks(BASE)
SimpleTreeMarkFilter replace
Marks([A, B])
SimpleTreeMarkFilter xor
Marks([])
normal gU
Marks([A, B])
assert_equal('xor', simpletree#FilterSource())
const LAST = simpletree#MarkRevision()
SimpleTreeMarkClear
assert_true(simpletree#MarkRevision() > LAST)
SimpleTreeClose
assert_false(simpletree#CanMarkFilter())

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-filter-errors.log')
  cquit 1
endif
qa!
