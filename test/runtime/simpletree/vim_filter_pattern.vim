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
g:simpletree_hide_dotfiles = 0
g:simpletree_filter_mode = 'daemon'
runtime plugin/simpletree.vim

const ROOT = tempname()
const DIR = ROOT .. '/Src'
const A = DIR .. '/深/Alpha File.RS'
const B = DIR .. '/beta.rs'
const OTHER = ROOT .. '/docs/beta.rs'
const HIDDEN = ROOT .. '/.hidden.rs'
const MARK = ROOT .. '/manual.txt'
const ALL = [A, B, DIR, OTHER, HIDDEN]
for path in [A, B, OTHER, HIDDEN, MARK, ROOT .. '-other/Src/beta.rs']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['text'], path)
endfor
g:events = []
augroup PatternEvents
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:events, copy(g:simpletree_event))
augroup END

def Check(source: string, paths: list<string>)
  assert_equal(source, simpletree#FilterSource())
  assert_equal(sort(copy(paths)), simpletree#ExternalFilteredPaths())
  assert_equal({source: source, count: len(paths), query: ''}, g:events[-1])
enddef

def State(): list<any>
  return [win_getid(), winwidth(0), winsaveview(), getcwd(), argv(), getqflist({changedtick: 0}),
    getloclist(0, {changedtick: 0}), getreginfo('r'), getreginfo('"'), @/,
    simpletree#ExternalMarkedPaths(), simpletree#CanRedoMarks(), simpletree#MarkRevision()]
enddef

assert_false(simpletree#FilterPattern('.*'))
execute 'edit ' .. fnameescape(MARK)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
assert_false(simpletree#FilterPattern('.*'))
assert_true(simpletree#MarkPaths([MARK, DIR]))
assert_true(simpletree#MarkPaths([B]))
normal gU
assert_true(simpletree#CanRedoMarks())
cursor(1, 1)
simpletree#OnCollapse()
assert_equal(1, line('$'))
setreg('r', ALL, 'V')
SimpleTreeFilterRegister r
normal H
for i in range(200)
  if simpletree#TestGetState().loading_count == 0 && len(simpletree#MarkPatternView()) == 3
    break
  endif
  sleep 10m
endfor
assert_equal(sort([A, B, OTHER]), sort(keys(simpletree#MarkPatternView())))
win_gotoid(EDITOR)
execute 'lcd ' .. fnameescape(ROOT .. '-other')
win_execute(TREE, 'noautocmd vertical resize 23')
setqflist([], ' ', {items: [{filename: MARK, lnum: 1}]})
setreg('r', MARK)
setreg('"', 'unchanged')
@/ = 'previous search'
const BEFORE = State()

# Only the explicit directory is eligible. Its implicit sibling docs
# and the ancestor Src/深 cannot be selected. A hidden file can be.
set ignorecase smartcase
assert_false(simpletree#FilterPattern('^docs$'))
assert_false(simpletree#FilterPattern('^Src/深$'))
SimpleTreeFilterPattern ^Src$
Check('pattern', [DIR])
assert_equal([], simpletree#ExternalFilteredPaths(true))
SimpleTreeFilterBack
SimpleTreeFilterPattern ^\.
Check('pattern', [HIDDEN])
SimpleTreeYankFilter a
assert_equal(['.hidden.rs'], getreg('a', true, true))
SimpleTreeFilterBack
SimpleTreeFilterPattern! ^src$
Check('pattern-invert', [A, B, OTHER, HIDDEN])
SimpleTreeFilterBack
SimpleTreeFilterPattern ^src/.*\.rs$
Check('pattern', [A, B])
SimpleTreeFilterPattern! ^src/深/alpha file\.rs$
Check('pattern-invert', [B])
assert_equal(BEFORE, State())

# Preserve the forward branch on failure and on an equivalent result.
win_gotoid(TREE)
g:simpletree_terminal_ui = 1
assert_match('反选正则:1', simpletree#StatusLine())
normal [F
Check('pattern', [A, B])
assert_match('正则:2', simpletree#StatusLine())
const AT = simpletree#FilterRevision()
const EVENTS = len(g:events)
assert_true(simpletree#FilterPattern('.*'))
for pattern in ['', '\(', '^SRC/', '\C^src/', '\%#=1^SRC/', 'not found']
  assert_false(simpletree#FilterPattern(pattern), pattern)
endfor
assert_false(simpletree#FilterPattern('.*', true))
set noignorecase
assert_false(simpletree#FilterPattern('^src/'))
set ignorecase nosmartcase nomagic
assert_false(simpletree#FilterPattern('^SRC/.*'))
assert_true(simpletree#FilterPattern('\m^SRC/.*'))
set magic smartcase
g:simpletree_filter_max_results = 1
assert_false(simpletree#FilterPattern('beta'))
g:simpletree_filter_max_results = 500
delete(A)
assert_false(simpletree#FilterPattern('beta'))
mkdir(A)
assert_false(simpletree#FilterPattern('Alpha', true))
delete(A, 'd')
writefile(['restored'], A)
assert_true(simpletree#CanFilterForward())
assert_equal(AT, simpletree#FilterRevision())
assert_equal(EVENTS, len(g:events))
normal ]F
Check('pattern-invert', [B])
SimpleTreeFilterCombine subtract
Check('subtract', [A])
normal [F[F
assert_true(simpletree#FilterPattern('\Vsrc/深/alpha file.rs'))
Check('pattern', [A])
assert_false(simpletree#CanFilterForward())
normal [F
assert_true(simpletree#FilterPattern('\c^SRC/BETA'))
Check('pattern', [B])

# No implicit fallback to the previous snapshot while Git is pending,
# in a different tab or during a temporary name search.
tabnew
assert_false(simpletree#FilterPattern('beta'))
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
  assert_false(simpletree#FilterPattern('beta'))
  assert_true(simpletree#GitFilterPending())
  SimpleTreeFilterBack
  SimpleTreeFilterForward
endif
Check('pattern', [B])
simpletree#TestSetFilter('beta')
assert_false(simpletree#FilterPattern('beta'))
normal gF
assert_equal(1, line('$'))
normal gR
assert_equal(sort([MARK, DIR, B]), simpletree#ExternalMarkedPaths())
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-pattern-errors.log')
  cquit 1
endif
qa!
