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
const A = ROOT .. '/a.txt'
const B = ROOT .. '/b.txt'
const DIR = ROOT .. '/sub'
const C = DIR .. '/hidden file.rs'
const OTHER = tempname()
const OUTSIDE = OTHER .. '/other.txt'
for path in [A, B, C, OUTSIDE]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['original'], path)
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

def Check(paths: list<string>, undo: bool, redo: bool)
  assert_equal(paths, simpletree#ExternalMarkedPaths())
  assert_equal(undo, simpletree#CanUndoMarks())
  assert_equal(redo, simpletree#CanRedoMarks())
enddef

execute 'edit ' .. fnameescape(A)
const EDITOR = win_getid()
# A WhichKey-style prefix alone must not suppress the tree's longer bindings.
nnoremap g <Cmd>let g:user_prefix = 1<CR>
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
Select(A)
sleep 80m
assert_match('MarkUndo', maparg('gU', 'n'))
assert_match('MarkRedo', maparg('gR', 'n'))
const PLAIN = getline(1, '$')
Check([], false, false)

# A partially marked range adds only B. Undo must keep A and the cursor.
simpletree#OnMarkToggle()
Select(A)
execute "normal vj\<Space>"
Check([A, B], true, false)
const POSITION = getcurpos()
SimpleTreeStats!
normal gU
Check([A], true, true)
assert_equal(POSITION, getcurpos())
assert_equal(1, simpletree#TestGetState().render_stats.last_changed_lines)
assert_equal(1, simpletree#TestGetState().render_stats.renders)
normal gU
Check([], false, true)
assert_equal(PLAIN, getline(1, '$'))
normal gM
normal gR
Check([A], true, true)
Select(A)
normal gm
Check([A, B, DIR], true, false)
normal gm
normal gU
Check([A], true, true)
normal gR
normal gM
Check([], true, false)
normal gU
Check([A, B, DIR], true, true)
normal gR

# Import from an editor without stealing focus. Replaying uses the recorded
# paths even if the lists have changed or the tree now hides those files.
win_gotoid(EDITOR)
const VIEW = winsaveview()
setqflist([], ' ', {items: mapnew([A, C, A, OUTSIDE], (_, p) => ({filename: p, lnum: 1}))})
setloclist(0, [], ' ', {items: [{filename: B, lnum: 1}]})
SimpleTreeMarkQuickfix
SimpleTreeMarkQuickfix!
Check([A, B, C], true, false)
SimpleTreeMarkUndo
SimpleTreeMarkQuickfix
Check([A, C], true, true)
SimpleTreeMarkUndo
Check([], true, true)
setqflist([], 'r')
SimpleTreeMarkRedo
Check([A, C], true, true)
assert_equal(EDITOR, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal([], getqflist())
tabnew
SimpleTreeMarkRedo
Check([A, C], true, true)
tabclose

# Inversion changes both directions in one step. A snapshot filter keeps
# its original rows while the badges, including a collapsed one, change.
win_gotoid(TREE)
normal gI
Check([B, C], true, false)
normal gU
Check([A, C], true, true)
normal gV
Select(C)
normal gR
Check([B, C], true, false)
assert_equal('marked', simpletree#FilterSource())
assert_equal(-1, match(getline(1, '$'), 'b.txt'))
normal gM
normal gU
assert_match(' M$', getline('.'))
normal gF
Select(C)
assert_match(' M$', getline('.'))
normal gA
normal gA
normal gU
Check([B, C], true, true)

# Forget missing paths throughout the log, including unmarked redo entries.
assert_equal(0, delete(A))
SimpleTreeRefresh
Select(B)
Check([B, C], true, false)
writefile(['new file'], A)
normal gM
assert_equal(0, delete(C))
normal gU
Check([B], true, true)
writefile(['different file'], C)
normal gR
normal gU
Check([B], true, true)

# A successful filesystem rename is a boundary. No history command can
# move it back or re-mark a newly created file under the old name.
Select(B)
feedkeys("\<C-U>renamed.txt\<CR>", 't')
simpletree#OnRename()
Select(ROOT .. '/renamed.txt')
Check([], false, false)
assert_false(simpletree#MarkUndo())
assert_false(filereadable(B))
assert_equal(['original'], readfile(ROOT .. '/renamed.txt'))

# The destination of an overwrite now refers to a different file.
writefile(['replacement'], B)
SimpleTreeRefresh
Select(ROOT .. '/renamed.txt')
simpletree#OnMarkToggle()
Select(B)
feedkeys("\<C-U>renamed.txt\<CR>y\<CR>", 't')
simpletree#OnRename()
Select(ROOT .. '/renamed.txt')
Check([], false, false)
assert_equal(['replacement'], readfile(ROOT .. '/renamed.txt'))

# A mark undo leaves the clipboard intact. Successful paste ends history.
simpletree#OnMarkToggle()
simpletree#OnCopy()
normal gM
normal gU
Select(DIR)
simpletree#OnPaste()
for attempt in range(200)
  if filereadable(DIR .. '/renamed.txt') && !simpletree#CanUndoMarks()
    break
  endif
  sleep 20m
endfor
Check([], false, false)
assert_equal(['replacement'], readfile(DIR .. '/renamed.txt'))

# A pending copy still completes in its original tree. The callback must
# leave the next root's marks and history intact.
Select(A)
simpletree#OnCopy()
Select(DIR)
g:transferred = []
autocmd User SimpleTreePathsChanged g:transferred = copy(g:simpletree_event.paths)
simpletree#OnPaste()
assert_true(simpletree#ExternalSetRoot(OTHER))
setqflist([], ' ', {items: [{filename: OUTSIDE, lnum: 1}]})
SimpleTreeMarkQuickfix
for attempt in range(200)
  if !empty(g:transferred)
    break
  endif
  sleep 20m
endfor
autocmd! User SimpleTreePathsChanged
assert_equal([DIR .. '/a.txt'], g:transferred)
assert_equal(['new file'], readfile(DIR .. '/a.txt'))
Check([OUTSIDE], true, false)
assert_true(simpletree#ExternalSetRoot(ROOT))

if has('unix')
  Select(C)
  simpletree#OnMarkToggle()
  normal gM
  var moved = tempname()
  assert_equal(0, rename(DIR, moved))
  system('ln -s ' .. shellescape(moved) .. ' ' .. shellescape(DIR))
  assert_equal(0, v:shell_error)
  assert_false(simpletree#MarkUndo(), 'do not re-mark a path through an escaping parent')
  Check([], false, false)
endif

# Root changes discard both directions. A user binding and explicit
# remapping survive a fresh tree buffer.
Select(A)
simpletree#OnMarkToggle()
normal gM
normal gU
Check([A], true, true)
assert_true(simpletree#ExternalSetRoot(OTHER))
Select(OUTSIDE)
Check([], false, false)
SimpleTreeClose
nnoremap gU <Cmd>let g:user_undo = 1<CR>
g:simpletree_mappings = {'gU': 'call:Invalid', 'gR': '', 'gY': 'mark_redo', 'gZ': 'mark_undo'}
execute 'SimpleTree ' .. fnameescape(OTHER)
Select(OUTSIDE)
assert_match('user_undo', maparg('gU', 'n'))
assert_equal('', maparg('gR', 'n'))
assert_match('MarkUndo', maparg('gZ', 'n'))
assert_match('MarkRedo', maparg('gY', 'n'))
for i in range(66)
  simpletree#OnMarkToggle()
endfor
for i in range(64)
  normal gZ
endfor
Check([], false, true)
normal gY
Check([OUTSIDE], true, true)
SimpleTreeClose
nunmap gU
nnoremap gRz <Cmd>let g:user_redo = 1<CR>
g:simpletree_mappings = {'gUz': 'refresh'}
execute 'SimpleTree ' .. fnameescape(ROOT)
assert_equal('', maparg('gU', 'n'))
assert_match('OnRefresh', maparg('gUz', 'n'))
assert_equal('', maparg('gR', 'n'))
assert_match('user_redo', maparg('gRz', 'n'))
Check([], false, false)
if has('unix')
  # Long paths reach the memory budget before the 64-step limit. The
  # oldest complete batches must expire without leaving a partial step.
  var deep = ROOT .. repeat('/' .. repeat('d', 180), 4)
  mkdir(deep, 'p')
  var files = mapnew(range(90), (_, i) => deep .. printf('/%02d.md', i))
  for path in files
    writefile([], path)
  endfor
  setqflist([], ' ', {items: mapnew(files, (_, path) => ({filename: path, lnum: 1}))})
  for i in range(32)
    SimpleTreeMarkQuickfix
    SimpleTreeMarkClear
  endfor
  var retained = 4 * 1024 * 1024 / (len(files) * (strlen(files[0]) + 64))
  assert_true(retained > 0 && retained < 64)
  for i in range(retained)
    assert_true(simpletree#MarkUndo())
    assert_equal(i % 2 == 0 ? files : [], simpletree#ExternalMarkedPaths())
  endfor
  assert_false(simpletree#CanUndoMarks())
endif
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-history-errors.log')
  cquit 1
endif
qa!
