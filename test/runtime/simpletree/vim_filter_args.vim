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
g:simpletree_hide_dotfiles = 1
g:simpletree_filter_mode = 'daemon'
g:simpletree_filter_max_results = 2
runtime plugin/simpletree.vim

const ROOT = tempname()
const A = ROOT .. '/src/main.rs'
const B = ROOT .. '/src/deep/字 file' .. (has('unix') ? ':1' : '')
const HIDDEN = ROOT .. '/.config/options'
const OTHER = ROOT .. '/other/src/main.rs'
for path in [A, B, HIDDEN, OTHER, ROOT .. '/manual.txt', ROOT .. '/src/peer.txt']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(repeat(['test'], 100), path)
endfor
g:events = []
augroup ArgFilterEvents
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:events, copy(g:simpletree_event))
augroup END

def Lines(): list<string>
  return getbufline(g:tree_buffer, 1, '$')
enddef

def Await(name: string)
  for i in range(200)
    if match(Lines(), name) >= 0 && simpletree#TestGetState().loading_count == 0
      return
    endif
    sleep 20m
  endfor
  assert_report('waiting for ' .. name .. ' in ' .. string(Lines()))
enddef

def Snapshot(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), arglistid(), argidx(), argv(),
    getreginfo('"'), @/, getqflist({id: 0, changedtick: 0})]
enddef

execute 'cd ' .. fnameescape(ROOT)
edit manual.txt
execute 'argadd src/main.rs src/main.rs .config/options ' .. fnameescape(B)
const EDITOR = win_getid()
SimpleTree
const TREE = win_getid()
g:tree_buffer = bufnr()
Await('manual.txt')
assert_true(simpletree#MarkPaths([ROOT .. '/src', A]))
assert_true(simpletree#MarkPaths([B]))
SimpleTreeMarkUndo
const ORIGINAL = Lines()
assert_equal(-1, match(ORIGINAL, 'main.rs\|字 file'))
arglocal
:%argdelete
execute 'argadd ' .. fnameescape(B)
assert_true(arglistid() > 0)
win_gotoid(EDITOR)
lcd other
assert_equal(4, argc())
setqflist([], ' ', {items: [{filename: OTHER, lnum: 1}]})
setreg('"', 'keep')
@/ = 'preserved'
cursor(75, 3)
normal! zt
win_execute(TREE, 'noautocmd vertical resize 23')
const SOURCE = Snapshot()

# Clear a filter while the first listing of src/ is in flight. Its late
# reply must neither expand the branch nor resize the editor.
SimpleTreeFilterArgs
SimpleTreeClearFilter
Await('manual.txt')
sleep 60m
assert_equal(ORIGINAL, Lines())
assert_equal(SOURCE, Snapshot())

# Supersede a recursive query before its replies. The namesake in :lcd
# must not replace the original argument. Hidden files and duplicates
# do not count towards the two-file limit.
simpletree#TestSetFilter('manual')
SimpleTreeFilterArgs
Await('字 file')
sleep 60m
assert_equal(SOURCE, Snapshot())
assert_equal({source: 'args', count: 2, query: ''}, g:events[-1])
assert_equal('args', simpletree#FilterSource())
assert_true(match(Lines(), 'main.rs') >= 0)
assert_equal(-1, match(Lines(), 'manual.txt\|peer.txt\|other\|options'))
assert_false(bufloaded(A))
assert_false(bufloaded(B))
assert_true(simpletree#CanRedoMarks())
const RENDERS = simpletree#TestGetState().render_stats.renders
const EVENTS = len(g:events)
assert_true(simpletree#FilterArgs())
assert_equal(RENDERS, simpletree#TestGetState().render_stats.renders)
assert_equal(EVENTS, len(g:events))

# The limit applies after the intersection. Marking src/ does not select B.
g:simpletree_filter_max_results = 1
assert_false(simpletree#FilterArgs())
SimpleTreeFilterArgs!
assert_equal({source: 'args-marked', count: 1, query: ''}, g:events[-1])
assert_match('filter:args-marked(1)', simpletree#StatusLine())
assert_true(match(Lines(), 'main.rs') >= 0)
assert_equal(-1, match(Lines(), '字 file'))
SimpleTreeMarkRedo
assert_equal([ROOT .. '/src', B, A], simpletree#ExternalMarkedPaths())
assert_false(simpletree#FilterArgs(true))
assert_equal(-1, match(Lines(), '字 file'))
g:simpletree_filter_max_results = 2
SimpleTreeFilterArgs!
assert_equal(2, g:events[-1].count)
SimpleTreeMarkUndo
assert_true(match(Lines(), '字 file') >= 0, 'snapshot survives mark changes')
assert_equal(SOURCE, Snapshot())

# The tree reads its own local list. A directory mark does not count.
win_gotoid(TREE)
const LOCAL = argv()
g:simpletree_terminal_ui = 1
assert_match('已标参数:2', simpletree#StatusLine())
assert_false(simpletree#FilterArgs(true))
assert_equal('args-marked', simpletree#FilterSource())
SimpleTreeFilterArgs
assert_match('参数:1', simpletree#StatusLine())
assert_true(strdisplaywidth(simpletree#StatusLine()) <= winwidth(0))
g:simpletree_terminal_ui = 0
assert_equal(LOCAL, argv())
assert_equal({source: 'args', count: 1, query: ''}, g:events[-1])
assert_equal(-1, match(Lines(), 'main.rs'))
SimpleTreeReveal src/deep
if has('unix')
  # A readable argument can live in a temporarily unlistable directory.
  # Reapplying the snapshot must retry the failed scan without a new event.
  const dir = fnamemodify(B, ':h')
  const permissions = getfperm(dir)
  const before = len(g:events)
  try
    assert_equal(1, setfperm(dir, '--x------'))
    SimpleTreeRefresh
    Await('deep')
  finally
    assert_equal(1, setfperm(dir, permissions))
  endtry
  SimpleTreeFilterArgs
  assert_equal(before, len(g:events))
else
  SimpleTreeRefresh
endif
Await('字 file')
const BEFORE = Lines()
const ARG_EVENTS = len(g:events)
:%argdelete
assert_false(simpletree#FilterArgs())
execute 'argadd ' .. fnameescape(HIDDEN)
assert_false(simpletree#FilterArgs())
execute 'argadd ' .. fnameescape(A) .. ' ' .. fnameescape(ROOT .. '/missing')
assert_false(simpletree#FilterArgs())
assert_false(simpletree#FilterArgs(true), 'validate even the unmarked entries')
assert_equal(ARG_EVENTS, len(g:events))
assert_equal(BEFORE, Lines())
assert_true(simpletree#CanRedoMarks())
assert_equal([ROOT .. '/src', A], simpletree#ExternalMarkedPaths())
normal gF
assert_equal(ORIGINAL, Lines())
win_gotoid(EDITOR)
assert_equal(SOURCE, Snapshot())

# The listener's newer view wins, even before the first redraw.
autocmd User SimpleTreeFilterChanged ++once SimpleTreeClearFilter
assert_false(simpletree#FilterArgs())
assert_equal('', simpletree#FilterSource())
assert_equal(ORIGINAL, Lines())
tabnew
assert_false(simpletree#FilterArgs())
tabclose
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-args-errors.log')
  cquit 1
endif
qa!
