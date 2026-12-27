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
g:simpletree_filter_mode = 'loaded'
g:simpletree_width = 48
runtime plugin/simpletree.vim

const ROOT = tempname()
const MANUAL = ROOT .. '/open/manual.txt'
const MARK = ROOT .. '/work/deep/marked file.rs'
const BOOK = ROOT .. '/docs/guide.txt'
const GROUP = ROOT .. '/collection'
const OUTSIDE = ROOT .. '-other'
const BOOKMARKS = [BOOK, GROUP, ROOT, ROOT .. '/gone', ROOT .. '/.private/secret',
  OUTSIDE .. '/external', ROOT .. '/alias', ROOT .. '/escape/external',
  ROOT .. '/docs/../open/manual.txt', 'open/manual.txt']
for path in [MANUAL, MARK, BOOK, GROUP .. '/child.txt', ROOT .. '/open/peer.txt',
    ROOT .. '/.private/secret', OUTSIDE .. '/external']
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['test'], path)
endfor
if has('unix')
  for [target, name] in [[MANUAL, 'alias'], [OUTSIDE, 'escape']]
    system('ln -s ' .. shellescape(target) .. ' ' .. shellescape(ROOT .. '/' .. name))
    assert_equal(0, v:shell_error)
  endfor
endif
writefile([json_encode(BOOKMARKS)], g:simpletree_bookmarks_file)

g:events = []
augroup SavedPathEvents
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:events, copy(g:simpletree_event))
augroup END

def Lines(): list<string>
  return getbufline(g:tree_buffer, 1, '$')
enddef

def Await(name: string)
  for i in range(250)
    if match(Lines(), name) >= 0 && simpletree#TestGetState().loading_count == 0
      return
    endif
    sleep 20m
  endfor
  assert_report('waiting for ' .. name .. ' in ' .. string(Lines()))
enddef

def RenderState(): list<number>
  var stats = simpletree#TestGetState().render_stats
  return [stats.epoch, stats.renders, len(g:events)]
enddef

execute 'edit ' .. fnameescape(MANUAL)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
g:tree_buffer = bufnr()
Await('manual.txt')
sleep 80m
const ORIGINAL = Lines()
assert_equal(-1, match(ORIGINAL, 'marked file'))
assert_match('FilterMarked', maparg('gV', 'n'))
assert_match('FilterBookmarks', maparg('gB', 'n'))
simpletree#TestSetFilter('manual')
const BEFORE = RenderState()
normal gV
assert_equal(BEFORE, RenderState(), 'empty marks keep the existing view')

# Import a file the tree has never scanned. Replace a previous filter from
# the editor without altering its window, the marks or the quickfix list.
win_gotoid(EDITOR)
setqflist([], ' ', {items: [{filename: MARK, lnum: 1}]})
SimpleTreeMarkQuickfix
const RESULT = getqflist()
const VIEW = winsaveview()
SimpleTreeFilterMarked
Await('marked file')
assert_equal(EDITOR, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(RESULT, getqflist())
assert_equal([MARK], simpletree#ExternalMarkedPaths())
assert_equal('marked', simpletree#FilterSource())
assert_equal({source: 'marked', count: 1, query: ''}, g:events[-1])
assert_equal(-1, match(Lines(), 'manual.txt'))
win_gotoid(TREE)
assert_match('filter:marked(1)', simpletree#StatusLine())
const ACTIVE = RenderState()
normal gV
assert_equal(ACTIVE, RenderState(), 'an unchanged snapshot is a no-op')

# Limit applies after rejecting missing, hidden and unrelated paths.
g:simpletree_filter_max_results = 1
normal gB
assert_equal(ACTIVE, RenderState(), 'do not publish a partial snapshot')
g:simpletree_filter_max_results = 2
normal gB
# A newer reveal outside the snapshot must retire a pending reveal.
# Neither the async scan nor its fallback timer may steal the cursor.
SimpleTreeReveal docs/guide.txt
cursor(1, 1)
SimpleTreeReveal open/manual.txt
Await('guide.txt')
assert_equal(ROOT, simpletree#ExternalSelectedPath())
assert_equal({source: 'bookmarks', count: 2, query: ''}, g:events[-1])
assert_true(match(Lines(), 'collection') >= 0)
assert_equal(-1, match(Lines(), 'child.txt\|escape\|alias\|manual.txt\|marked file'))
assert_equal(BOOKMARKS, json_decode(readfile(g:simpletree_bookmarks_file)[0]))
assert_equal([MARK], simpletree#ExternalMarkedPaths())

# Reading, opening or refreshing a temporary branch cannot persist expansion.
SimpleTreeReveal docs/guide.txt
assert_equal(BOOK, simpletree#ExternalSelectedPath())
SimpleTreeRefresh
Await('guide.txt')

# A refresh while a bookmark is missing caches an empty parent. If the
# file returns, retrying the same snapshot must update just that branch.
const BOOK_EVENTS = len(g:events)
assert_equal(0, delete(BOOK))
SimpleTreeRefresh
Await('docs')
assert_equal(-1, match(Lines(), 'guide.txt'))
writefile(['test'], BOOK)
normal gB
Await('guide.txt')
assert_equal(BOOK_EVENTS, len(g:events))
normal gF
Await('manual.txt')
assert_equal(ORIGINAL, Lines())

# A change to marks affects badges immediately, but rows only on reapply.
normal gV
Await('marked file')
SimpleTreeReveal work/deep
simpletree#OnMarkToggle()
assert_equal(1, g:events[-1].count)
normal gV
assert_equal(2, g:events[-1].count)
assert_equal([ROOT .. '/work/deep', MARK], simpletree#ExternalMarkedPaths())
SimpleTreeMarkClear
assert_true(match(Lines(), 'marked file') >= 0)
normal gF
assert_equal(ORIGINAL, Lines())

# Start a recursive search and supersede it before processing its reply.
g:simpletree_filter_mode = 'daemon'
simpletree#TestSetFilter('manual')
SimpleTreeFilterBookmarks
Await('guide.txt')
sleep 80m
assert_equal('bookmarks', simpletree#FilterSource())
assert_equal(-1, match(Lines(), 'manual.txt'))
if has('unix')
  # Even reapplying the same snapshot cancels an in-flight Git request.
  var bin = tempname()
  mkdir(bin)
  writefile(['#!/bin/sh', 'exec sleep 2'], bin .. '/git')
  setfperm(bin .. '/git', 'rwxr-xr-x')
  var previous = $PATH
  $PATH = bin .. ':' .. $PATH
  SimpleTreeFilterGit
  $PATH = previous
  assert_true(simpletree#GitFilterPending())
  var before = RenderState()
  normal gB
  assert_false(simpletree#GitFilterPending())
  assert_equal(before, RenderState())
endif
normal gF
cursor(1, 1)
simpletree#OnCollapse()
assert_equal(1, line('$'))
normal gB
Await('guide.txt')
SimpleTreeReveal docs/guide.txt
simpletree#OnBookmarkToggle()
assert_true(match(Lines(), 'guide.txt') >= 0)
normal gB
assert_equal({source: 'bookmarks', count: 1, query: ''}, g:events[-1])
assert_equal(-1, match(Lines(), 'guide.txt'))
normal gF
assert_equal(1, line('$'), 'restore the previously collapsed root')

# The cached root predates this new branch. A disabled watcher should not
# prevent a mark imported from quickfix from appearing in the snapshot.
const NEW_FILE = ROOT .. '/recent/new.txt'
mkdir(fnamemodify(NEW_FILE, ':h'))
writefile(['test'], NEW_FILE)
setqflist([], ' ', {items: [{filename: NEW_FILE, lnum: 1}]})
SimpleTreeMarkQuickfix
normal gV
Await('new.txt')
assert_equal([NEW_FILE], simpletree#ExternalMarkedPaths())
tabnew
SimpleTreeFilterBookmarks
assert_equal('marked', simpletree#FilterSource())
tabclose
normal gF
assert_equal(1, line('$'))
SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-saved-paths-errors.log')
  cquit 1
endif
qa!
