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
const OTHER = ROOT .. '-sibling'
const LIST = 'paths with spaces.txt'
const A = ROOT .. '/a.txt'
const B = ROOT .. '/b.txt'
const NAME = has('unix') ? 'sub/ 字 面 [1]*$%#\:1' : 'sub/ 字 面 [1]$%#'
const NAMES = sort(['.hidden', 'a.txt', 'sub', NAME])
const MARKS = mapnew(NAMES, (_, name) => ROOT .. '/' .. name)
mkdir(ROOT .. '/sub', 'p')
mkdir(OTHER, 'p')
for path in [A, B, ROOT .. '/.hidden', ROOT .. '/' .. NAME, OTHER .. '/b.txt']
  writefile(['original'], path)
endfor
execute 'cd ' .. fnameescape(OTHER)
execute 'edit ' .. fnameescape(A)
const EDITOR = win_getid()
nnoremap g <Cmd>let g:prefix = 1<CR>
execute 'SimpleTree ' .. fnameescape(ROOT)
simpletree#OnRevealActive(A)
for i in range(200)
  if simpletree#ExternalSelectedPath() ==# A && simpletree#TestGetState().loading_count == 0
    break
  endif
  sleep 20m
endfor
assert_equal(A, simpletree#ExternalSelectedPath())
assert_match('YankMarked', maparg('gY', 'n'))
assert_match('MarkRegister', maparg('gP', 'n'))
simpletree#OnMarkToggle()
const ROW = getcurpos()
const HEIGHT = line('$')
const ROWS = [NAME, './sub/', ROOT .. '/.hidden', NAME, A]
setreg('a', ROWS, 'V')
execute "normal \"agP"
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
assert_equal(ROW, getcurpos())
assert_equal(HEIGHT, line('$'))
assert_equal(-1, match(getline(1, '$'), 'hidden'))
normal gU
assert_equal([A], simpletree#ExternalMarkedPaths())
setreg('a', 'a.txt')
normal gR
assert_equal(MARKS, simpletree#ExternalMarkedPaths())

# Export includes hidden files, the collapsed directory and its child.
normal gY
assert_equal(NAMES, getreg('"', true, true))
assert_equal('V', getregtype('"'))
execute "normal \"bgY"
assert_equal(NAMES, getreg('b', true, true))
SimpleTreeYankMarked! c
assert_equal(MARKS, getreg('c', true, true))

# In a filter showing only A, the hidden marks must participate too.
# Operations on sub/ affect its own mark independently of its child.
def CheckSet(expected: list<string>)
  assert_equal(expected, simpletree#ExternalMarkedPaths())
  normal gU
  assert_equal(MARKS, simpletree#ExternalMarkedPaths())
  normal gR
  assert_equal(expected, simpletree#ExternalMarkedPaths())
  normal gU
  assert_equal(MARKS, simpletree#ExternalMarkedPaths())
  assert_equal('quickfix', simpletree#FilterSource())
enddef

setqflist([], ' ', {items: [{filename: A, lnum: 1}]})
normal gQ
const DIR = ROOT .. '/sub'
const WITHOUT_DIR = [ROOT .. '/.hidden', A, ROOT .. '/' .. NAME]
const INPUT = ['./sub/', B, 'b.txt', DIR]
setreg('"', INPUT, 'V')
SimpleTreeStats!
SimpleTreeMarkRegister!
assert_equal(1, simpletree#TestGetState().render_stats.renders)
CheckSet([B, DIR])
SimpleTreeMarkIntersectRegister
CheckSet([DIR])
SimpleTreeMarkSubtractRegister
CheckSet(WITHOUT_DIR)
assert_equal(INPUT, getreg('"', true, true))
setreg('"', NAMES, 'V')
setreg('r', 'b.txt')
SimpleTreeMarkIntersectRegister r
CheckSet([])
writefile(mapnew(INPUT, (_, row) => row .. "\r"), LIST)
execute 'SimpleTreeMarkFile! ' .. fnameescape(LIST)
CheckSet([B, DIR])
execute 'SimpleTreeMarkIntersectFile ' .. fnameescape(LIST)
CheckSet([DIR])
execute 'SimpleTreeMarkSubtractFile ' .. fnameescape(LIST)
CheckSet(WITHOUT_DIR)

# A no-op or a bad final row must preserve the redo step. Redo must
# replay the original paths, even after changing the file and register.
SimpleTreeStats!
SimpleTreeMarkRegister! b
SimpleTreeMarkIntersectRegister c
SimpleTreeMarkSubtractRegister r
setreg('r', ['sub/', '../b.txt'], 'V')
writefile(['sub/', 'missing'], LIST)
for mode in ['replace', 'intersect', 'subtract', 'invalid']
  assert_false(simpletree#MarkRegister('r', mode))
  assert_false(simpletree#MarkFile(LIST, mode))
endfor
assert_equal(0, simpletree#TestGetState().render_stats.renders)
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
normal gR
assert_equal(WITHOUT_DIR, simpletree#ExternalMarkedPaths())
normal gU
normal gF
assert_equal(['original'], readfile(ROOT .. '/' .. NAME))
normal gM
SimpleTreeYankMarked b
assert_equal(NAMES, getreg('b', true, true))
normal gP
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
normal gM
SimpleTreeMarkRegister c
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
normal gU
assert_equal([], simpletree#ExternalMarkedPaths())

# The list filename follows cwd. Its contents always follow the tree root.
win_gotoid(EDITOR)
const VIEW = winsaveview()
writefile([A], LIST, 'b')
execute 'SimpleTreeMarkFile ' .. fnameescape(LIST)
assert_equal([A], simpletree#ExternalMarkedPaths())
writefile(mapnew(ROWS, (_, row) => row .. "\r"), LIST)
execute 'SimpleTreeMarkFile ' .. fnameescape(LIST)
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
SimpleTreeMarkUndo
assert_equal([A], simpletree#ExternalMarkedPaths())
SimpleTreeMarkRegister a
assert_true(simpletree#CanRedoMarks())
SimpleTreeMarkRedo
assert_equal(MARKS, simpletree#ExternalMarkedPaths())
SimpleTreeMarkUndo
assert_equal(EDITOR, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(NAMES, getreg('"', true, true))

# No partial imports, renders or lost redo steps on any failure.
SimpleTreeStats!
const BAD = ['', '.', '..', '../b.txt', ROOT, OTHER .. '/b.txt', 'b.txt/', 'missing',
  'sub/../a.txt', 'sub//x', "b.txt\na.txt", "b.txt\ra.txt"]
for invalid in BAD
  setreg('x', ['b.txt', invalid], 'V')
  assert_false(simpletree#MarkRegister('x'), string(invalid))
  writefile(['b.txt', invalid], LIST)
  assert_false(simpletree#MarkFile(LIST), string(invalid))
endfor
writefile(["b.txt\r"], LIST, 'b')
assert_false(simpletree#MarkFile(LIST))
setreg('x', ['b.txt'], "\<C-V>5")
assert_false(simpletree#MarkRegister('x'))
assert_false(simpletree#MarkRegister('='))
assert_false(simpletree#YankMarked('xy'))
assert_false(simpletree#MarkFile('missing'))
assert_false(simpletree#MarkFile(OTHER))
assert_false(simpletree#MarkFile('-'))
writefile([], LIST)
assert_false(simpletree#MarkFile(LIST))
writefile(repeat(['b.txt'], 50001), LIST)
assert_false(simpletree#MarkFile(LIST))
assert_false(simpletree#FilterFile(LIST))
writefile([repeat('a', 8 * 1024 * 1024 + 1)], LIST, 'b')
assert_false(simpletree#MarkFile(LIST))
assert_false(simpletree#FilterFile(LIST))
if has('unix')
  writefile(['b.txt'], LIST)
  for [source, link] in [[LIST, 'list-link'], [OTHER, ROOT .. '/escape'], [B, ROOT .. '/leaf']]
    system('ln -s ' .. shellescape(source) .. ' ' .. shellescape(link))
    assert_equal(0, v:shell_error)
  endfor
  assert_false(simpletree#MarkFile('list-link'))
  assert_false(simpletree#FilterFile('list-link'))
  for bad in ['escape/b.txt', 'leaf']
    setreg('x', ['b.txt', bad], 'V')
    assert_false(simpletree#MarkRegister('x'))
    assert_false(simpletree#FilterRegister('x'))
  endfor
endif
assert_equal(0, simpletree#TestGetState().render_stats.renders)
assert_true(simpletree#CanRedoMarks())
assert_equal([A], simpletree#ExternalMarkedPaths())
writefile(['b.txt'], LIST)
tabnew
assert_false(simpletree#MarkFile(LIST))
assert_false(simpletree#YankMarked('b'))
assert_false(simpletree#MarkRegister('b'))
tabclose
assert_equal([A], simpletree#ExternalMarkedPaths())
assert_true(simpletree#MarkFile(LIST))
assert_equal([A, B], simpletree#ExternalMarkedPaths())
assert_false(simpletree#CanRedoMarks())
delete(B)
assert_false(simpletree#YankMarked('b'))
assert_equal(NAMES, getreg('b', true, true))
SimpleTreeMarkClear
SimpleTreeClose

# Keep existing and longer user mappings, and pass register prefixes on
# explicitly remapped actions too.
nnoremap gY <Cmd>let g:user_yank = 1<CR>
nnoremap gPz <Cmd>let g:user_put = 1<CR>
g:simpletree_mappings = {'gT': 'mark_register', 'gZ': 'yank_marked'}
execute 'SimpleTree ' .. fnameescape(ROOT)
assert_match('user_yank', maparg('gY', 'n'))
assert_equal('', maparg('gP', 'n'))
assert_match('user_put', maparg('gPz', 'n'))
execute "normal \"agT"
execute "normal \"dgZ"
assert_equal(['a.txt'], getreg('d', true, true))
if has('linux') && strlen(ROOT) < 400
  # Two individually valid lists. The combined removals and additions
  # exceed 4 MiB, so replacement must not destroy the pending redo step.
  var deep = ROOT .. repeat('/' .. repeat('d', 225), 16)
  mkdir(deep, 'p')
  var files = mapnew(range(1200), (_, i) => deep .. printf('/%04d', i))
  for path in files
    writefile([], path)
  endfor
  setreg('m', files[: 599], 'V')
  setreg('n', files[600 :], 'V')
  SimpleTreeMarkRegister! m
  SimpleTreeMarkRegister a
  SimpleTreeMarkUndo
  assert_false(simpletree#MarkRegister('n', 'replace'))
  assert_true(simpletree#CanRedoMarks())
  assert_equal(files[: 599], simpletree#ExternalMarkedPaths())
  assert_true(simpletree#MarkRegister('n'))
  assert_false(simpletree#MarkRegister('a', 'intersect'))
  assert_equal(1200, simpletree#MarkedCount())
  SimpleTreeMarkUndo
  assert_equal(files[: 599], simpletree#ExternalMarkedPaths())
endif
SimpleTreeClose

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-register-errors.log')
  cquit 1
endif
qa!
