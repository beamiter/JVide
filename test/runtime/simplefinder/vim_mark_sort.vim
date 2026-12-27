" Stable, reversible location ordering of marked grep rows.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase lines=26 columns=152
scriptencoding utf-8
let s:runtime = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:runtime)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 60
let g:simplefinder_root = tempname()
call mkdir(g:simplefinder_root)
runtime plugin/simplefinder.vim

function! s:Wait(pattern) abort
  for i in range(300)
    if getline(1) !~# 'searching' && getline(1) =~# a:pattern
      return
    endif
    sleep 10m
  endfor
  throw 'expected ' .. a:pattern .. ', got ' .. string(getline(1, 6))
endfunction

function! s:Order(expected, focused) abort
  let rows = filter(getline(4, line('$') - 1), {_, text -> text =~# '^.\* '})
  call assert_equal(a:expected, map(rows, {_, text -> matchstr(text, '\w\.txt:\d\+')}))
  call assert_equal(a:focused + 4, line('.'))
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['甲 hit hit end', 'hit second'] + repeat(['gap'], 7) + ['hit tenth'], 'B.txt')
  call writefile(['a hit hit'], 'a.txt')
  edit a.txt
  let s:owner = win_getid()
  call assert_false(simplefinder#SortMarks())

  " Three snapshots of one line, two with the same start but different
  " ranges. Preserve those ties in both directions, including on export.
  SimpleFinderIGrep hit end
  call s:Wait('1 result')
  call feedkeys("\<F10>\<C-u>hit hit", 'xt')
  call s:Wait('1 marked.*2 results')
  call feedkeys("\<Tab>\<C-u>hit", 'xt')
  call s:Wait('2 marked.*4 results')
  call feedkeys("\<F10>", 'xt')
  call assert_false(simplefinder#SortMarks(1))
  call assert_equal('', maparg('<S-F4>', 'n'))
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call feedkeys("\<F4>", 'xt')
  call assert_match('Shift-F4 sort', getline(1))
  let s:ascending = ['B.txt:1', 'B.txt:1', 'B.txt:1', 'B.txt:2', 'B.txt:10', 'a.txt:1']
  let s:descending = reverse(copy(s:ascending))
  call feedkeys("\<S-F4>", 'xt')
  call s:Order(s:ascending, 2)
  call assert_false(simplefinder#SortMarks())
  call feedkeys("\<S-F4>", 'xt')
  call s:Order(s:descending, 3)
  SimpleFinderMarkUp
  let s:manual = ['a.txt:1', 'B.txt:10', 'B.txt:1', 'B.txt:2', 'B.txt:1', 'B.txt:1']
  call s:Order(s:manual, 2)
  SimpleFinderMarkSort!
  call s:Order(s:descending, 3)
  call feedkeys("\<Tab>\<S-F9>\<S-F9>", 'xt')
  call s:Order(s:manual, 2)
  SimpleFinderMarkUndo
  call s:Order(s:descending, 3)
  " An explicit no-op must leave redo and the parked search intact.
  SimpleFinderMarkSort!
  SimpleFinderMarkRedo
  call s:Order(s:manual, 2)
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  call assert_equal('', maparg('<S-F4>', 'n'))
  call feedkeys("\<C-u>missing", 'xt')
  call s:Wait('6 marked.*0 results')
  call feedkeys("\<S-F10>\<S-F9>\<S-F10>\<C-q>", 'xt')
  cclose
  call assert_equal(s:descending, map(getqflist(), {_, r -> bufname(r.bufnr) .. ':' .. r.lnum}))
  call assert_equal([3, 1, 1, 9, 5, 5], map(getqflist(), {_, r -> r.col}))
  call assert_equal([[[8, 15]], [[4, 11]], [[4, 7], [8, 11]]],
        \ map(getqflist()[3 :], {_, r -> r.user_data.matches}))

  " Fixed direction commands and location lists. A new change cancels redo.
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call feedkeys("\<F10>\<F4>\<F10>", 'xt')
  call assert_false(simplefinder#SortMarks(1))
  call feedkeys("\<S-F4>\<S-F9>\<S-Down>", 'xt')
  SimpleFinderMarkSort
  call s:Order(s:ascending[2 :], 0)
  SimpleFinderMarkUndo
  call assert_true(simplefinder#SortMarks(1))
  SimpleFinderMarkRedo
  call assert_match('No mark change to redo', getline('$'))
  call feedkeys("\<C-l>", 'xt')
  lclose
  call assert_equal(s:owner, win_getid())
  call assert_equal(s:descending[: 3], map(getloclist(0), {_, r -> bufname(r.bufnr) .. ':' .. r.lnum}))

  " Unnamed buffers have separate identities. Check even the stationary
  " middle row before a sort or either replay, including renamed buffers.
  enew
  call setline(1, 'group first')
  let s:first = bufnr()
  enew
  call setline(1, 'group second')
  let s:second = bufnr()
  enew
  file last.txt
  call setline(1, 'group last')
  let s:last = bufnr()
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! group
  call feedkeys("\<F10>\<F4>", 'xt')
  call assert_match('Shift-F4 排序', getline(1))
  call win_execute(s:owner, 'file changed.txt')
  call assert_false(simplefinder#SortMarks(1))
  call assert_match('Buffer renamed', getline('$'))
  call win_execute(s:owner, 'file last.txt')
  call assert_true(simplefinder#SortMarks(1))
  call assert_match('group first', getline(6))
  call setbufvar(s:second, '&buflisted', 0)
  SimpleFinderMarkUndo
  call assert_match('Buffer unavailable', getline('$'))
  call assert_match('group last', getline(4))
  call setbufvar(s:second, '&buflisted', 1)
  SimpleFinderMarkUndo
  call assert_match('group first', getline(4))
  call setbufline(s:last, 1, 'changed')
  SimpleFinderMarkRedo
  call assert_match('Buffer changed', getline('$'))
  call assert_false(simplefinder#SortMarks(1))
  call assert_match('group first', getline(4))
  call feedkeys("\<C-c>", 'xt')

  " Respect global, buffer-local and equivalent shifted function keys.
  nnoremap <S-F4> <Cmd>let g:owned = 1<CR>
  SimpleFinderGrepBuffers! group
  call feedkeys("\<F10>\<F4>\<S-F4>", 'xt')
  call assert_equal(1, get(g:, 'owned', 0))
  call assert_notmatch('Shift-F4', getline(1))
  nunmap <S-F4>
  call feedkeys("\<F4>", 'xt')
  nnoremap <buffer> <S-F4> <Cmd>let g:owned = 2<CR>
  call feedkeys("\<F4>\<S-F4>", 'xt')
  call assert_equal(2, get(g:, 'owned', 0))
  call feedkeys("\<Esc>", 'xt')
  nunmap <buffer> <S-F4>
  nnoremap <F16> <Nop>
  call feedkeys("\<F4>", 'xt')
  call assert_notmatch('SortMarks', maparg('<S-F4>', 'n'))
  SimpleFinderMarkSort!
  call feedkeys("\<C-q>", 'xt')
  call assert_equal([s:second, s:first], map(getqflist(), {_, r -> r.bufnr}))
  cclose
  nunmap <F16>

  " Rebind on the first sort after :wincmd T, then replay from a filter
  " that hides all marks. The review and final export share the order.
  SimpleFinderGrepBuffers! group
  call feedkeys("\<F10>\<F4>", 'xt')
  wincmd T
  call feedkeys("\<S-F4>", 'xt')
  call assert_match('group second', getline(4))
  call assert_match('group first', getline('.'))
  call feedkeys("\<F4>missing\<S-F9>\<F4>", 'xt')
  call assert_match('group first', getline(4))
  call feedkeys("\<F4>\<S-F10>\<C-q>", 'xt')
  call assert_equal([s:second, s:first], map(getqflist(), {_, r -> r.bufnr}))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  execute 'cd ' .. fnameescape(s:runtime)
  call delete(g:simplefinder_root, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
