vim9script

# Run from a built checkout with -Nu NONE -n -i NONE -es. Keep timings
# separate from correctness tests so scheduling never changes their result.
set nocompatible nomore hidden noswapfile encoding=utf-8
execute 'set runtimepath^=' .. fnameescape(getcwd() .. '/runtime')
const ROOT = tempname()
const PROJECT = ROOT .. '/project'
g:simpletree_state_file = ROOT .. '/state.json'
g:simpletree_bookmarks_file = ROOT .. '/bookmarks.json'
g:simpletree_persist_width = 0
g:simpletree_auto_refresh = 0
g:simpletree_auto_follow = 0
g:simpletree_use_watcher = 0
g:simpletree_git_status = 0
g:simpletree_git_ignore = 0
g:simpletree_width = 32
g:simpletree_fit_names = 1
runtime plugin/simpletree.vim
runtime plugin/simplemulti.vim

def MeasureTree(): dict<any>
  if empty(jvide#daemon#Path())
    throw 'Build jvide-daemon with ./utils/build.sh before measuring the tree'
  endif
  var leaves: list<string> = []
  for i in range(8)
    var dir = PROJECT .. '/branch' .. i
    mkdir(dir, 'p')
    for j in range(500)
      writefile([], dir .. printf('/file%03d.txt', j))
    endfor
    add(leaves, dir .. '/file013.txt')
  endfor
  execute 'edit ' .. fnameescape(leaves[0])
  execute 'SimpleTree ' .. fnameescape(PROJECT)
  for leaf in leaves
    simpletree#OnRevealActive(leaf)
    for attempt in range(200)
      if simpletree#ExternalSelectedPath() ==# leaf && simpletree#TestGetState().loading_count == 0
        break
      endif
      sleep 20m
    endfor
    assert_equal(leaf, simpletree#ExternalSelectedPath())
  endfor
  assert_equal(4009, line('$'))
  simpletree#OnBookmarkToggle()
  simpletree#OnRevealActive(leaves[0])
  simpletree#OnBookmarkToggle()
  SimpleTreeStats!
  var started = reltime()
  for i in range(12)
    simpletree#OnMarkToggle()
  endfor
  var mark = reltimefloat(reltime(started)) * 1000.0 / 12
  var stats = simpletree#TestGetState().render_stats
  started = reltime()
  for i in range(100)
    simpletree#OnBookmarkNext()
  endfor
  var jump = reltimefloat(reltime(started)) * 1000.0 / 100
  assert_equal(leaves[0], simpletree#ExternalSelectedPath())
  # Measure a complete gm / gM pair on a clean set of 500 siblings.
  simpletree#OnMarkClear()
  SimpleTreeStats!
  started = reltime()
  for i in range(6)
    simpletree#OnMarkSiblings()
    assert_equal(500, simpletree#MarkedCount())
    simpletree#OnMarkClear()
    assert_equal(0, simpletree#MarkedCount())
  endfor
  var batch = reltimefloat(reltime(started)) * 1000.0 / 6
  var batch_stats = simpletree#TestGetState().render_stats
  SimpleTreeClose
  return {mark_ms: mark, bookmark_ms: jump, reused: stats.cache_hits, rebuilt: stats.cache_misses,
    mark_batch_ms: batch, batch_reused: batch_stats.cache_hits, batch_rebuilt: batch_stats.cache_misses}
enddef

def MeasureSelections(): float
  enew!
  var prefix = repeat('中', 1000000)
  var start = strlen(prefix) + 1
  setline(1, prefix .. repeat('API_one ', 1000))
  var spans = mapnew(range(1000), (_, i) => ({lnum: 1, col: start + 8 * i, length: 7}))
  assert_true(simplemulti#SelectRanges(spans))
  var times: list<float> = []
  for i in range(11)
    var started = reltime()
    var result = simplemulti#SelectionTexts()
    add(times, reltimefloat(reltime(started)) * 1000.0)
    assert_equal(repeat(['API_one'], 1000), result)
  endfor
  return sort(times, 'f')[5]
enddef

try
  var measurements = MeasureTree()
  measurements.selection_texts_ms = MeasureSelections()
  if empty(v:errors)
    writefile([json_encode(measurements)], '/dev/stdout', 'a')
  endif
catch
  assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  delete(ROOT, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
