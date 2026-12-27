" Local snapshots, repeated source rows and undo within a ranked result.
set nocompatible encoding=utf-8 hidden nomore noswapfile columns=140 lines=26
let s:root = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 60
let g:simplefinder_lines_max = 3
runtime plugin/simplefinder.vim

try
  " Blank lines before and across a batch boundary do not consume the cap.
  let s:buf = bufnr()
  call setline(1, repeat([" \t"], 511) + ['重复 one', '', 'middle', '重复 one', 'outside'])
  SimpleFinderLines
  call assert_match('3 results', getline(1))
  call assert_match('512: 重复 one', getline(4))
  call assert_match('515: 重复 one', getline(6))
  call feedkeys("\<Tab>middle\<Tab>", 'xt')
  call assert_match('2 marked', getline(1))
  call assert_match('514: middle', getline(4))
  call assert_false(empty(prop_list(4)))
  " Force the pending empty query through the local filter immediately.
  call feedkeys("\<C-u>\<C-o>", 'xt')
  call assert_equal([], prop_list(4))
  call assert_match('\* 512:', getline(4))
  call assert_notmatch('\* 515:', getline(6))
  call feedkeys("\<C-j>\<C-j>\<Tab>\<C-q>", 'xt')
  call assert_equal([[s:buf, 512], [s:buf, 514], [s:buf, 515]],
        \ map(getqflist(), {_, q -> [q.bufnr, q.lnum]}))
  cclose
  let g:simplefinder_lines_max = 0
  SimpleFinderLines
  call assert_match('1 result\>', getline(1))
  call feedkeys("\<Esc>", 'xt')

  " Independently marked duplicates have identical labels but distinct data.
  file fixture.py
  let s:owner = win_getid()
  let s:items = map(range(1, 3), {_, i -> {'bufnr': s:buf, 'lnum': 512,
        \ 'text': 'common', 'user_data': {'row': i}}})
  call add(s:items, {'bufnr': s:buf, 'lnum': 515, 'text': 'right'})
  call setqflist([], ' ', {'items': s:items, 'idx': 2})
  let s:original = getqflist()
  SimpleFinderQuickfix common
  call feedkeys("\<Tab>\<Tab>\<C-k>", 'xt')
  let s:before = getline(4, 6)
  let s:highlights = prop_list(5)
  call assert_false(empty(s:highlights))
  call feedkeys("\<C-d>\<C-d>", 'xt')
  call assert_match('2 hidden', getline(1))
  call feedkeys("\<C-r>\<C-r>", 'xt')
  call assert_equal(s:before, getline(4, 6))
  call assert_equal(5, line('.'))
  call assert_equal(s:highlights, prop_list(5))
  call feedkeys("\<C-l>", 'xt')
  lclose
  call assert_equal(s:original[0:1], getloclist(0))
  call assert_equal(2, getloclist(0, {'idx': 0}).idx)

  " A new query must not resurrect the saved row at its old screen index.
  SimpleFinderQuickfix common
  call feedkeys("\<C-j>\<C-d>\<C-u>right\<C-r>", 'xt')
  call assert_match('1 result\>', getline(1))
  call assert_match('515  right', getline(4))
  call assert_notmatch('common', join(getline(4, '$'), ' '))
  call feedkeys("\<C-u>common\<C-l>", 'xt')
  lclose
  call assert_equal(s:original[0:2], getloclist(0))

  " A new picker resolves names again and can restore an empty result. An
  " externally replaced source still prevents a subsequent undo.
  file renamed.py
  SimpleFinderLoclist common
  call assert_match('renamed.py', getline(4))
  call feedkeys(repeat("\<C-d>", 3), 'xt')
  call assert_match('No matches', getline(4))
  call feedkeys("\<C-r>", 'xt')
  call assert_match('common', getline(4))
  call setloclist(s:owner, [{'text': 'new'}], 'r')
  call feedkeys("\<C-r>", 'xt')
  call assert_match('Source list or window changed', getline('$'))
  call assert_match('2 hidden', getline(1))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:original, getqflist())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, s:root .. '/tests/snapshot-errors.log')
  cquit 1
endif
qall!
