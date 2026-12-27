vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_auto_follow = 0
g:simpletree_auto_refresh = 0
g:simpletree_use_watcher = 0
g:simpletree_persist_width = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_hide_dotfiles = 0
runtime plugin/simpletree.vim

const ROOT = tempname()
const CWD = ROOT .. '-other'
const NAME = has('unix') ? 'src/deep/字 [1] $HOME:1' : 'src/deep/字 [1]'
const FILE = ROOT .. '/' .. NAME
const HIDDEN = ROOT .. '/.hidden'
const DIR = ROOT .. '/group'
const MARK = DIR .. '/marked'
const SAVED = [HIDDEN, DIR, FILE]
mkdir(CWD)
for path in [FILE, HIDDEN, MARK]
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(['test'], path)
endfor
g:published = 0
augroup ExportFilterEvents
  autocmd!
  autocmd User SimpleResultsChanged g:published += 1
augroup END

def View(): list<any>
  return [win_getid(), winsaveview(), winwidth(0), getcwd(), argv(), getloclist(0, {changedtick: 0}),
    simpletree#ExternalMarkedPaths(), simpletree#MarkRevision(), simpletree#CanRedoMarks(),
    simpletree#FilterSource(), simpletree#FilterRevision(), simpletree#CanFilterForward(),
    simpletree#CanFilterBack(), getreginfo('r'), @/]
enddef

def Targets(): list<any>
  return [getqflist({id: 0, changedtick: 0}), getqflist({nr: '$'}), g:published,
    getreginfo('"'), getreginfo('a'), getreginfo('0')]
enddef

def Rejected()
  var before = [View(), Targets()]
  assert_equal([], simpletree#ExternalFilteredPaths())
  assert_equal([], simpletree#ExternalFilteredPaths(true))
  assert_false(simpletree#YankFilter('a'))
  assert_false(simpletree#YankFilter())
  assert_false(simpletree#FilteredQuickfix())
  assert_equal(before, [View(), Targets()])
enddef

execute 'edit ' .. fnameescape(MARK)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
assert_true(simpletree#MarkPaths([MARK]))
assert_true(simpletree#MarkPaths([DIR]))
normal gU
setreg('a', 'preserve')
setreg('"', 'unnamed')
@/ = 'unchanged'
setqflist([], ' ', {title: 'first', items: [{filename: MARK, lnum: 1}]})
setqflist([], ' ', {title: 'second', items: [{filename: MARK, lnum: 1}]})
silent colder
Rejected()

# The input can change and even disappear from the display. Only explicit
# paths in the saved snapshot are exported, never ancestor rows or children.
setreg('r', [FILE, HIDDEN, DIR .. '/', FILE], 'V')
SimpleTreeFilterRegister r
setreg('r', MARK)
normal H
for i in range(200)
  if simpletree#TestGetState().loading_count == 0 && keys(simpletree#MarkPatternView()) ==# [FILE]
    break
  endif
  sleep 10m
endfor
assert_equal([FILE], keys(simpletree#MarkPatternView()))
win_gotoid(EDITOR)
execute 'lcd ' .. fnameescape(CWD)
win_execute(TREE, 'noautocmd vertical resize 26')
const BEFORE = View()
var copy_paths = simpletree#ExternalFilteredPaths()
assert_equal(SAVED, copy_paths)
remove(copy_paths, 0)
assert_equal(SAVED, simpletree#ExternalFilteredPaths())
assert_equal([HIDDEN, FILE], simpletree#ExternalFilteredPaths(true))
const INITIAL = Targets()
assert_false(simpletree#YankFilter('='))
assert_equal(INITIAL, Targets())
SimpleTreeYankFilter a
assert_equal(['.hidden', 'group', NAME], getreg('a', true, true))
assert_equal('V', getregtype('a'))
SimpleTreeYankFilter! A
assert_equal(['.hidden', 'group', NAME] + SAVED, getreg('a', true, true))
SimpleTreeYankFilter!
assert_equal(SAVED, getreg('"', true, true))
assert_equal(INITIAL[: 2], Targets()[: 2])
assert_equal(BEFORE, View())

# Check every saved entry before changing a register, publishing results
# or creating quickfix buffers, including directories that would be omitted.
g:simpletree_filter_max_results = 2
Rejected()
g:simpletree_filter_max_results = 500
rename(DIR, DIR .. '-orig')
writefile(['file'], DIR)
Rejected()
delete(DIR)
rename(DIR .. '-orig', DIR)
delete(HIDDEN)
Rejected()
mkdir(HIDDEN)
Rejected()
delete(HIDDEN, 'd')
writefile(['restored'], HIDDEN)
assert_false(bufexists(FILE))
assert_false(bufexists(HIDDEN))
tabnew
Rejected()
tabclose

const REGISTERS = Targets()[3 :]
SimpleTreeFilteredQuickfix
assert_equal(1, g:published)
assert_equal('SimpleTree filtered files', getqflist({title: 0}).title)
assert_equal(3, getqflist({nr: 0}).nr)
assert_equal([[HIDDEN, 1, 1], [FILE, 1, 1]],
  mapnew(getqflist(), (_, row) => [getbufinfo(row.bufnr)[0].name, row.lnum, row.col]))
assert_false(bufloaded(FILE))
assert_false(bufloaded(HIDDEN))
assert_equal(REGISTERS, Targets()[3 :])
assert_equal(BEFORE, View())
silent colder
assert_equal('second', getqflist({title: 0}).title)
silent cnewer

# Directories have their own exact register entry, never a quickfix row.
setreg('r', DIR)
SimpleTreeFilterRegister r
assert_equal([DIR], simpletree#ExternalFilteredPaths())
assert_equal([], simpletree#ExternalFilteredPaths(true))
SimpleTreeYankFilter
assert_equal(['group'], getreg('"', true, true))
const DIRECTORY = Targets()
assert_false(simpletree#FilteredQuickfix())
assert_equal(DIRECTORY, Targets())
SimpleTreeFilterBack
assert_equal(SAVED, simpletree#ExternalFilteredPaths())
assert_true(simpletree#CanFilterForward())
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
  Rejected()
  assert_true(simpletree#GitFilterPending())
  SimpleTreeFilterForward
  assert_false(simpletree#GitFilterPending())

  # A buffer for the same inode under another name would jump to MARK.
  var alias = ROOT .. '/hardlink'
  system('ln ' .. shellescape(MARK) .. ' ' .. shellescape(alias))
  if v:shell_error == 0
    assert_true(simpletree#FilterAllPaths([FILE, alias]))
    var original = Targets()
    assert_false(simpletree#FilteredQuickfix())
    assert_equal(original, Targets())
    assert_equal(sort([FILE, alias]), simpletree#ExternalFilteredPaths())

    # Failure must release the new buffers, including the first link,
    # while preserving FILE's existing unlisted quickfix buffer.
    var extra = ROOT .. '/aaa'
    var first = ROOT .. '/z-hard1'
    var second = ROOT .. '/z-hard2'
    writefile(['extra'], extra)
    writefile(['shared'], first)
    system('ln ' .. shellescape(first) .. ' ' .. shellescape(second))
    assert_equal(0, v:shell_error)
    var buffers = mapnew(getbufinfo(), (_, b) => b.bufnr)
    assert_true(simpletree#FilterAllPaths([FILE, extra, first, second]))
    assert_false(simpletree#FilteredQuickfix())
    assert_equal(buffers, mapnew(getbufinfo(), (_, b) => b.bufnr))
    assert_equal(original, Targets())
    assert_true(simpletree#FilterAllPaths([second]))
    assert_true(simpletree#FilteredQuickfix())
    assert_equal([second], mapnew(getqflist(), (_, row) => getbufinfo(row.bufnr)[0].name))
  endif
  var odd = ROOT .. "/line\nbreak"
  writefile(['odd'], odd)
  setqflist([], ' ', {items: [{filename: FILE, lnum: 1}, {filename: odd, lnum: 1}]})
  SimpleTreeFilterQuickfix
  Rejected()
endif
simpletree#TestSetFilter('marked')
Rejected()
SimpleTreeClearFilter
Rejected()
assert_equal([MARK], simpletree#ExternalMarkedPaths())
assert_true(simpletree#CanRedoMarks())
SimpleTreeMarkedQuickfix
assert_equal('SimpleTree marked files', getqflist({title: 0}).title)
assert_equal([MARK], mapnew(getqflist(), (_, row) => getbufinfo(row.bufnr)[0].name))
SimpleTreeClose
assert_equal([], simpletree#ExternalFilteredPaths())
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/filter-exports-errors.log')
  cquit 1
endif
qa!
