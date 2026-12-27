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
g:simpletree_filter_max_results = 3
runtime plugin/simpletree.vim

const ROOT = tempname()
const CWD = ROOT .. '-other'
const LIST = 'review list.txt'
const NAME = has('unix') ? 'src/deep/ 字 [1]*#%:1' : 'src/deep/ 字 [1]#%'
const A = ROOT .. '/' .. NAME
const B = ROOT .. '/src/other.txt'
const DIR = ROOT .. '/group'
const HIDDEN = ROOT .. '/.config/file'
for path in [A, B, HIDDEN, DIR .. '/child.txt', ROOT .. '/manual.txt', CWD .. '/' .. NAME]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['test'], path)
endfor
g:events = []
augroup PathListEvents
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:events, copy(g:simpletree_event))
augroup END

def Check(source: string, paths: list<string>, count: number)
  var expected = sort(copy(paths))
  for i in range(200)
    if simpletree#TestGetState().loading_count == 0 && sort(keys(simpletree#MarkPatternView())) ==# expected
      break
    endif
    sleep 20m
  endfor
  assert_equal(expected, sort(keys(simpletree#MarkPatternView())), source)
  assert_equal(source, simpletree#FilterSource())
  assert_equal({source: source, count: count, query: ''}, g:events[-1])
enddef

def Snapshot(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), argv(), getqflist({changedtick: 0}),
    getreginfo('"'), getreginfo('r'), @/, simpletree#ExternalMarkedPaths(), simpletree#CanRedoMarks()]
enddef

execute 'cd ' .. fnameescape(CWD)
execute 'edit ' .. fnameescape(ROOT .. '/manual.txt')
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
for i in range(200)
  if simpletree#TestGetState().loading_count == 0 && search('manual.txt', 'cnw') > 0
    break
  endif
  sleep 20m
endfor
assert_true(simpletree#MarkPaths([DIR, HIDDEN, A]))
assert_true(simpletree#MarkPaths([B]))
normal gU
cursor(1, 1)
simpletree#OnCollapse()
assert_equal(1, line('$'))
win_gotoid(EDITOR)
win_execute(TREE, 'noautocmd vertical resize 26')
const ROWS = [NAME, A, './group/', HIDDEN, 'src/other.txt', 'group']
writefile(mapnew(ROWS, (_, path) => path .. "\r"), LIST)
setreg('r', ROWS, 'V')
setreg('"', B, 'v')
@/ = 'original'
setqflist([], ' ', {items: [{filename: B, lnum: 1}]})
const BEFORE = Snapshot()

# A CRLF list in the editor's cwd selects the file under ROOT, not its
# namesake under CWD. Cancel any pending recursive search before it replies.
simpletree#TestSetFilter('manual')
execute 'SimpleTreeFilterFile ' .. fnameescape(LIST)
Check('file', [A, B], 3)
assert_match('group', join(getbufline(winbufnr(TREE), 1, '$')))
assert_equal(BEFORE, Snapshot())
assert_false(bufloaded(A))
g:simpletree_filter_max_results = 1
assert_false(simpletree#FilterRegister('r'))
execute 'SimpleTreeFilterFile! ' .. fnameescape(LIST)
Check('file-marked', [A], 1)
assert_notmatch('group', join(getbufline(winbufnr(TREE), 1, '$')))
SimpleTreeFilterRegister
Check('register', [B], 1)
SimpleTreeFilterRegister! r
Check('register-marked', [A], 1)
assert_equal(BEFORE, Snapshot())

# An explicit directory mark does not match the directory in ! mode
# or bring in any of its children when the directory alone is listed.
writefile(['group/', 'group/child.txt'], LIST)
assert_false(simpletree#FilterFile(LIST, true))
assert_equal('register-marked', simpletree#FilterSource())
writefile(['group/'], LIST, 'b')
assert_true(simpletree#FilterFile(LIST))
Check('file', [], 1)
assert_match('group', join(getbufline(winbufnr(TREE), 1, '$')))
g:simpletree_filter_max_results = 3
SimpleTreeFilterRegister r
Check('register', [A, B], 3)
const PICK = [A, B, A, HIDDEN]
const PRIOR = simpletree#FilterRevision()
assert_false(simpletree#FilterAllPaths(PICK))
assert_false(simpletree#FilterAllPaths([A, DIR]))
assert_equal(PRIOR, simpletree#FilterRevision())
assert_equal(BEFORE, Snapshot())
assert_true(simpletree#FilterAllPaths([A, B, A]))
Check('paths', [A, B], 2)
assert_equal(BEFORE, Snapshot())
assert_true(simpletree#FilterPaths(PICK))
Check('paths', [A, B], 2)
assert_true(simpletree#FilterPaths(PICK, true))
Check('paths-marked', [A], 1)
assert_equal([A, B, A, HIDDEN], PICK)
assert_equal(BEFORE, Snapshot())

# Invalid final records cancel the whole request, even if unmarked.
const EVENTS = len(g:events)
SimpleTreeStats!
assert_true(simpletree#FilterPaths(PICK, true))
for bad in ['', '../bad', 'missing', 'src/other.txt/', "src/other.txt\nx", CWD .. '/' .. NAME]
  writefile([NAME, bad], LIST)
  assert_false(simpletree#FilterFile(LIST, true), bad)
  setreg('x', [NAME, bad], 'V')
  assert_false(simpletree#FilterRegister('x', true), bad)
endfor
assert_false(simpletree#FilterPaths([]))
for bad in [[A, DIR], [A, NAME], [A, CWD .. '/' .. NAME], [HIDDEN], [B]]
  assert_false(simpletree#FilterPaths(bad, true), string(bad))
endfor
setreg('x', [A], "\<C-V>3")
assert_false(simpletree#FilterRegister('x'))
assert_false(simpletree#FilterRegister('='))
assert_false(simpletree#FilterFile(CWD))
assert_false(simpletree#FilterFile('-'))
assert_equal(EVENTS, len(g:events))
assert_equal(0, simpletree#TestGetState().render_stats.renders)
assert_equal(BEFORE, Snapshot())

# Neither a different register value nor a mark edit updates the snapshot.
setreg('r', [A, B], 'V')
SimpleTreeFilterRegister! r
SimpleTreeMarkRedo
Check('register-marked', [A], 1)
SimpleTreeFilterRegister! r
Check('register-marked', [A, B], 2)
setreg('r', B)
win_gotoid(TREE)
normal gU
Check('register-marked', [A, B], 2)
assert_false(simpletree#FilterRegister('r', true))
assert_true(simpletree#CanRedoMarks())
g:simpletree_terminal_ui = 1
assert_match('已标寄存器:2', simpletree#StatusLine())
normal gF
assert_equal(1, line('$'))
tabnew
assert_false(simpletree#FilterAllPaths([A]))
assert_false(simpletree#FilterPaths([A]))
assert_false(simpletree#FilterRegister('r'))
assert_false(simpletree#FilterFile(LIST))
assert_equal('', simpletree#FilterSource())
tabclose
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-lists-errors.log')
  cquit 1
endif
qa!
