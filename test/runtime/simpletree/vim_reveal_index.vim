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
g:simpletree_filter_mode = 'loaded'
runtime plugin/simpletree.vim

const ROOT = tempname()
const FIRST = ROOT .. '/head.txt'
const LAST = ROOT .. '/tail.txt'
const OUTSIDE = tempname()
const LITERAL = !has('win32') && !has('win32unix')
mkdir(ROOT .. '/sub', 'p')
for path in [FIRST, LAST, ROOT .. '/sub/nested.txt', OUTSIDE]
  writefile(['file'], path)
endfor
if LITERAL
  writefile(['distinct'], LAST .. '\')
endif

def AwaitSelection(path: string)
  for i in range(200)
    if simpletree#ExternalSelectedPath() ==# path && simpletree#TestGetState().loading_count == 0
      return
    endif
    sleep 20m
  endfor
  assert_equal(path, simpletree#ExternalSelectedPath())
enddef

execute 'edit ' .. fnameescape(FIRST)
const EDITOR = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
const TREE = win_getid()
AwaitSelection(FIRST)
sleep 80m

# Switching visible rows should not rebuild the tree, even for lookalikes.
const RENDERS = simpletree#TestGetState().render_stats.renders
for target in ['tail.txt', './head.txt', 'tail.txt']
  simpletree#OnRevealActive(target)
  assert_equal(target ==# 'tail.txt' ? LAST : FIRST, simpletree#ExternalSelectedPath())
endfor
if LITERAL
  execute 'SimpleTreeReveal ' .. fnameescape('tail.txt\')
  assert_equal(LAST .. '\', simpletree#ExternalSelectedPath())
endif
win_gotoid(EDITOR)
execute 'edit ' .. fnameescape(LAST)
simpletree#AutoFollow()
var row = getcurpos(TREE)[1]
var marks = filter(getmatches(TREE), (_, m) => m.group ==# 'SimpleTreeActiveFile')
assert_equal([[row]], mapnew(marks, (_, m) => m.pos1))
execute 'edit ' .. fnameescape(OUTSIDE)
simpletree#AutoFollow()
assert_equal([], filter(getmatches(TREE), (_, m) => m.group ==# 'SimpleTreeActiveFile'))
assert_equal(row, getcurpos(TREE)[1])
win_gotoid(TREE)
assert_equal(LAST, simpletree#ExternalSelectedPath())
assert_equal(RENDERS, simpletree#TestGetState().render_stats.renders)

# A same-line-count edit invalidates both reuse and the diff baseline.
var original = getline('.')
setlocal modifiable
setline('.', 'stale')
setlocal nomodifiable
simpletree#OnRevealActive('tail.txt')
assert_equal(original, getline('.'))

# Each of these operations shifts or removes rows in the index.
cursor(1, 1)
simpletree#OnCollapse()
assert_equal(1, line('$'))
simpletree#OnRevealActive('sub/nested.txt')
AwaitSelection(ROOT .. '/sub/nested.txt')
simpletree#OnCollapse()
assert_equal(ROOT .. '/sub', simpletree#ExternalSelectedPath())
simpletree#OnExpand()
assert_equal(ROOT .. '/sub/nested.txt', simpletree#ExternalSelectedPath())
var count = line('$')
g:simpletree_show_root = 0
simpletree#OnRevealActive('head.txt')
assert_equal(count - 1, line('$'))
assert_equal(FIRST, simpletree#ExternalSelectedPath())
simpletree#TestSetFilter('head')
simpletree#OnRevealActive('tail.txt')
assert_equal(FIRST, simpletree#ExternalSelectedPath())
simpletree#TestSetFilter('')
simpletree#OnRevealActive('tail.txt')
assert_equal(LAST, simpletree#ExternalSelectedPath())

SimpleTreeClose
if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/reveal-index-errors.log')
  cquit 1
endif
qa!
