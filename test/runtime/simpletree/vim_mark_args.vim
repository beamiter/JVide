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
runtime plugin/simpletree.vim

const ROOT = tempname()
const SRC = ROOT .. '/src'
const ALT = ROOT .. '/elsewhere'
const A = SRC .. '/a.txt'
const B = SRC .. '/.hidden'
const NAME = has('unix') ? 'sub/字 [1] $#:1' : 'sub/字 [1] $#'
const C = SRC .. '/' .. NAME
const D = ALT .. '/a.txt'
const OUTSIDE = ROOT .. '-other/b.txt'
for path in [A, B, C, D, ALT .. '/.hidden', ALT .. '/' .. NAME, SRC .. '/old', ALT .. '/old', OUTSIDE]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(path ==# A ? repeat(['test'], 120) : ['test'], path)
endfor

def LocalArgs(paths: list<string>)
  arglocal
  if argc() > 0
    :%argdelete
  endif
  if !empty(paths)
    execute 'argadd ' .. join(mapnew(paths, (_, path) => fnameescape(path)), ' ')
  endif
enddef

def Check(paths: list<string>)
  assert_equal(sort(copy(paths)), simpletree#ExternalMarkedPaths())
enddef

def Snapshot(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), arglistid(), argidx(), argv(),
    getreginfo('"'), getreginfo('a'), @/, getqflist({id: 0, changedtick: 0}), simpletree#FilterSource()]
enddef

execute 'cd ' .. fnameescape(SRC)
execute 'args a.txt .hidden a.txt ' .. fnameescape(NAME)
const EDITOR = win_getid()
assert_equal(0, arglistid())
assert_equal(4, argc())
assert_false(bufloaded(B))
assert_false(bufloaded(C))
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
simpletree#OnRevealActive(A)
for i in range(200)
  if simpletree#ExternalSelectedPath() ==# A && simpletree#TestGetState().loading_count == 0
    break
  endif
  sleep 20m
endfor
assert_equal(A, simpletree#ExternalSelectedPath())
win_gotoid(EDITOR)
execute 'lcd ' .. fnameescape(ALT)
setqflist([], ' ', {items: [{filename: A, lnum: 1}]})
SimpleTreeFilterQuickfix
assert_true(simpletree#MarkPaths([D]))
setreg('"', 'untouched')
setreg('a', ['kept'], 'V')
@/ = 'preserved'
cursor(80, 3)
normal! zt
win_execute(TREE, 'noautocmd vertical resize 21')

# All the original argument spellings also exist in the new cwd.
# Never open unloaded arguments or expand the filtered tree.
const SOURCE = Snapshot()
SimpleTreeStats!
SimpleTreeMarkArgs
Check([A, B, C, D])
SimpleTreeMarkArgs
assert_equal(1, simpletree#TestGetState().render_stats.renders)
SimpleTreeMarkUndo
Check([D])
SimpleTreeMarkRedo
Check([A, B, C, D])
assert_equal(SOURCE, Snapshot())
assert_false(bufloaded(B))
assert_false(bufloaded(C))

# The tree uses its own window's local list, not the last editor's list.
win_gotoid(TREE)
LocalArgs([B, D])
assert_true(arglistid() > 0)
const TREE_VIEW = Snapshot()
SimpleTreeMarkArgs!
Check([B, D])
normal gU
Check([A, B, C, D])
normal gR
Check([B, D])
assert_equal(TREE_VIEW, Snapshot())
win_gotoid(EDITOR)
assert_equal(SOURCE, Snapshot())
SimpleTreeMarkIntersectArgs
Check([B])
SimpleTreeMarkUndo
Check([B, D])
SimpleTreeMarkSubtractArgs
Check([D])
SimpleTreeMarkUndo
Check([B, D])
assert_equal(SOURCE, Snapshot())

# Any invalid entry cancels the whole operation and keeps pending redo.
SimpleTreeStats!
LocalArgs([])
assert_false(simpletree#MarkArgs('replace'))
for bad in [[B, OUTSIDE], [B, SRC], [B, SRC .. '/missing'], [B, 'remote:///x']]
  LocalArgs(bad)
  var before = Snapshot()
  for mode in ['add', 'replace', 'intersect', 'subtract']
    assert_false(simpletree#MarkArgs(mode), string(bad))
  endfor
  assert_equal(before, Snapshot())
endfor
if has('unix')
  var target = ROOT .. '/target'
  writefile([], target)
  system('ln -s ' .. shellescape(target) .. ' ' .. shellescape(ROOT .. '/link'))
  assert_equal(0, v:shell_error)
  LocalArgs([A, ROOT .. '/link'])
  assert_false(simpletree#MarkArgs('replace'))
endif
LocalArgs([A, B])
setbufvar(bufnr(A), 'simpleremote_workspace_id', 1)
assert_false(simpletree#MarkArgs('replace'))
setbufvar(bufnr(A), 'simpleremote_workspace_id', 0)
g:simpleremote_workspace = {mode: 'local', local_root: ROOT}
assert_false(simpletree#MarkArgs('replace'))
unlet g:simpleremote_workspace
assert_false(simpletree#MarkArgs('bad-mode'))

# Vim keeps a wiped entry's relative spelling, even after a directory
# change. Disk presence alone cannot identify a missing buffer.
execute 'lcd ' .. fnameescape(SRC)
LocalArgs(['a.txt', 'old'])
execute 'bwipeout! ' .. bufnr('old')
execute 'lcd ' .. fnameescape(ALT)
assert_true(filereadable('old'))
assert_false(simpletree#MarkArgs('replace'))
assert_true(simpletree#CanRedoMarks())
assert_equal(0, simpletree#TestGetState().render_stats.renders)
Check([B, D])

# Once the window has a buffer matching that spelling, use the same file
# as :argument. Vim itself now resolves the wiped entry in the new cwd.
badd old
const REBOUND = Snapshot()
SimpleTreeMarkArgs!
Check([A, ALT .. '/old'])
assert_equal(REBOUND, Snapshot())
SimpleTreeMarkUndo
Check([B, D])
argument 2
assert_equal(ALT .. '/old', expand('%:p'))

# A picker can verify a subset without being blocked by unrelated marks.
assert_true(simpletree#MarkPaths([SRC]))
assert_true(simpletree#ValidateMarkedFiles([B, D]))
assert_false(simpletree#ValidateMarkedFiles([]))
assert_false(simpletree#ValidateMarkedFiles([D, A]))
assert_false(simpletree#ValidateMarkedFiles([SRC]))
tabnew
LocalArgs([A])
assert_false(simpletree#MarkArgs())
assert_false(simpletree#ValidateMarkedFiles([B]))
tabclose
delete(B)
assert_false(simpletree#ValidateMarkedFiles([B, D]))
assert_true(simpletree#ValidateMarkedFiles([D]))
Check([SRC, B, D])
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-args-errors.log')
  cquit 1
endif
qa!
