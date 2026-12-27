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
const DIR = ROOT .. '/Src'
const A = DIR .. '/Alpha File.RS'
const B = DIR .. '/beta.rs'
const C = ROOT .. '/docs/Alpha File.RS'
const HIDDEN = ROOT .. '/.hidden.rs'
const TOP = ROOT .. '/beta.rs'
const GONE = ROOT .. '/gone.rs'
const OUTSIDE = ROOT .. '-other/beta.rs'
const BASE = [DIR, C, HIDDEN]
for path in [A, B, C, HIDDEN, TOP, GONE, OUTSIDE]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(path ==# A ? repeat(['test'], 120) : ['test'], path)
endfor
if has('unix')
  for [dest, link] in [[A, ROOT .. '/alias.rs'], [ROOT .. '-other', ROOT .. '/escape']]
    system('ln -s ' .. shellescape(dest) .. ' ' .. shellescape(link))
    assert_equal(0, v:shell_error)
  endfor
endif

def Check(paths: list<string>)
  assert_equal(sort(copy(paths)), simpletree#ExternalMarkedPaths())
enddef

execute 'edit ' .. fnameescape(A)
const EDITOR = win_getid()
assert_equal({}, simpletree#MarkPatternView())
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
cursor(80, 3)
normal! zt
const VIEW = winsaveview()
assert_true(VIEW.topline > 1)
setqflist([], ' ', {items: mapnew([A, B, TOP], (_, path) => ({filename: path, lnum: 1}))})
SimpleTreeFilterQuickfix
const BEFORE = getqflist()
setreg('"', 'unchanged')
@/ = 'original search'

# Ignore redraws, ordering and decorations, but report visible mark changes.
const FILES = simpletree#MarkPatternView()
assert_equal(sort([A, B, TOP]), sort(keys(FILES)))
assert_equal([false, false, false], values(FILES))
const TICK = getbufvar(winbufnr(TREE), 'changedtick')
SimpleTreeSortReverse
assert_true(getbufvar(winbufnr(TREE), 'changedtick') > TICK)
assert_equal(FILES, simpletree#MarkPatternView())

# API callers can have their own cwd/root. Reject even existing relative
# paths, and accept explicitly named hidden files without revealing them.
# A panel may temporarily squeeze the tree below its preferred width.
win_execute(TREE, 'noautocmd vertical resize 21')
const WIDTHS = [winwidth(TREE), winwidth(EDITOR)]
assert_notequal(g:simpletree_width, WIDTHS[0])
assert_true(simpletree#MarkPaths(BASE))
Check(BASE)
assert_equal(FILES, simpletree#MarkPatternView())
assert_equal(WIDTHS, [winwidth(TREE), winwidth(EDITOR)])
const INPUT = [A, C, A]
assert_true(simpletree#MarkPaths(INPUT, 'replace'))
Check([A, C])
var marks = simpletree#MarkPatternView()
assert_true(marks[A])
assert_false(FILES[A])
marks[B] = true
assert_false(simpletree#MarkPatternView()[B])
SimpleTreeMarkUndo
Check(BASE)
SimpleTreeStats!
assert_true(simpletree#MarkPaths(BASE))
for invalid in ['beta.rs', ROOT, OUTSIDE, ROOT .. '/missing', DIR .. '/../beta.rs']
  assert_false(simpletree#MarkPaths([A, invalid], 'replace'), invalid)
endfor
if has('unix')
  assert_false(simpletree#MarkPaths([A, ROOT .. '/alias.rs']))
  assert_false(simpletree#MarkPaths([A, ROOT .. '/escape/beta.rs']))
endif
assert_false(simpletree#MarkPaths([], 'replace'))
assert_false(simpletree#MarkPaths(INPUT, 'invalid'))
assert_equal(0, simpletree#TestGetState().render_stats.renders)
assert_true(simpletree#CanRedoMarks())
SimpleTreeMarkRedo
Check([A, C])
assert_true(simpletree#MarkPaths([C, HIDDEN], 'intersect'))
Check([C])
assert_true(simpletree#MarkPaths(INPUT, 'subtract'))
Check([])
assert_equal([A, C, A], INPUT)
assert_true(simpletree#MarkPaths(BASE))

# Root-relative names, spaces and Vim case controls. Only the displayed
# Src files can change. The same basename elsewhere is independent.
set ignorecase smartcase
SimpleTreeStats!
SimpleTreeMarkPattern ^src/.*\.rs$
Check(BASE + [A, B])
assert_equal(1, simpletree#TestGetState().render_stats.renders)
SimpleTreeMarkPattern! ^src/alpha file\.rs$
Check(BASE + [B])
SimpleTreeMarkUndo
Check(BASE + [A, B])
SimpleTreeMarkUndo
Check(BASE)
SimpleTreeStats!
SimpleTreeMarkPattern ^SRC/
SimpleTreeMarkPattern \C^src/
SimpleTreeMarkPattern \%#=1^SRC/
assert_false(simpletree#MarkPattern('\('))
assert_false(simpletree#MarkPattern(''))
assert_true(simpletree#MarkPattern('never matches'))
assert_equal(0, simpletree#TestGetState().render_stats.renders)
assert_true(simpletree#CanRedoMarks())
SimpleTreeMarkRedo
Check(BASE + [A, B])
SimpleTreeMarkPattern! \c^SRC/
Check(BASE)
SimpleTreeMarkPattern \Vsrc/alpha file.rs
Check(BASE + [A])
SimpleTreeMarkUndo
set noignorecase
SimpleTreeMarkPattern ^src/
Check(BASE)
set ignorecase nosmartcase nomagic
SimpleTreeMarkPattern ^SRC/.*
Check(BASE)
SimpleTreeMarkPattern \m^SRC/.*
Check(BASE + [A, B])
SimpleTreeMarkUndo
set magic
Check(BASE)
assert_equal('quickfix', simpletree#FilterSource())
assert_equal(EDITOR, win_getid())
assert_equal(WIDTHS, [winwidth(TREE), winwidth(EDITOR)])
assert_equal(VIEW, winsaveview())
assert_equal(BEFORE, getqflist())
assert_equal('unchanged', getreg('"'))
assert_equal('original search', @/)
tabnew
assert_equal({}, simpletree#MarkPatternView())
assert_false(simpletree#MarkPaths([A]))
assert_false(simpletree#MarkPattern('.*'))
tabclose
Check(BASE)

# Check stale and symlink rows against disk, and leave the collapsed
# docs child, dotfile and directory mark untouched in both directions.
SimpleTreeClearFilter
win_gotoid(TREE)
assert_equal(0, delete(GONE))
assert_true(has_key(simpletree#MarkPatternView(), GONE), 'snapshot uses displayed rows only')
SimpleTreeMarkPattern .*
Check(BASE + [A, B, TOP])
normal gU
Check(BASE)
normal gR
Check(BASE + [A, B, TOP])
SimpleTreeMarkPattern! .*
Check(BASE)
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/mark-pattern-errors.log')
  cquit 1
endif
qa!
