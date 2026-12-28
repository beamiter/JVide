" Slice interleaved snapshots by occurrence, in review order.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase lines=27 columns=150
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

function! s:Check(rows, focus) abort
  let rows = filter(getline(4, line('$') - 1), {_, text -> text =~# '^.\* '})
  call assert_equal(a:rows, map(rows, {_, text -> matchstr(text, '\w\.txt:\d\+')}))
  call assert_equal(4 + a:focus, line('.'))
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['甲 hit hit end', 'next hit'], 'a.txt')
  call writefile(['B hit hit', 'B hit'], 'b.txt')
  call writefile(['one hit'], 'c.txt')
  edit a.txt
  let s:owner = win_getid()
  " The plugin registers commands before autoloading the review code.
  call assert_equal(2, exists(':SimpleFinderMarkCount'))
  call assert_false(exists('*simplefinder#CountMarks'))
  " The panel must also handle complete printable mappings starting in :.
  nnoremap :S <Cmd>let g:stolen = 1<CR>
  SimpleFinderIGrep hit end
  call s:Wait('1 result')
  call assert_equal(['file', 'line', 'position'], getcompletion('SimpleFinderMarkCount! ', 'cmdline'))
  call assert_equal(['line'], getcompletion('SimpleFinderMarkCount l', 'cmdline'))
  call assert_equal([], getcompletion('SimpleFinderMarkCount file ', 'cmdline'))
  call assert_equal(['all', 'even', 'file', 'line', 'odd', 'position'],
        \ sort(getcompletion('SimpleFinderMarkSlice ', 'cmdline')))
  call assert_equal(['position'], getcompletion('SimpleFinderMarkSlice! p', 'cmdline'))
  call assert_equal(['even', 'odd'], sort(getcompletion('SimpleFinderMarkSlice file ', 'cmdline')))
  call assert_false(simplefinder#SliceMarks('1'))
  call feedkeys("\<F10>\<C-u>hit hit", 'xt')
  call s:Wait('1 marked.*2 results')
  call feedkeys("\<F10>\<C-u>hit", 'xt')
  call s:Wait('3 marked.*5 results')
  call feedkeys("\<F10>\<C-u>absent", 'xt')
  call s:Wait('8 marked.*0 results')
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call assert_false(simplefinder#SliceMarks('line 2'))
  call assert_false(simplefinder#CountMarks('2'))
  call feedkeys("\<F4>" .. repeat("\<Down>", 3), 'xt')
  let s:all = ['a.txt:1', 'a.txt:1', 'b.txt:1', 'a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2', 'c.txt:1']
  call s:Check(s:all, 3)
  call feedkeys(":SimpleFinderMarkSlice 1\<Esc>", 'xt')
  call s:Check(s:all, 3)
  " Count defaults to line. Slice # keeps the slice default of file.
  " A row with two byte ranges is still just one marked snapshot.
  call feedkeys(":SimpleFinderMarkCount 2\<CR>", 'xt')
  call s:Check(['b.txt:1', 'b.txt:1'], 1)
  call feedkeys("\<S-F9>:SimpleFinderMarkSlice #3\<CR>", 'xt')
  call s:Check(['b.txt:1', 'b.txt:1', 'b.txt:2'], 1)
  call feedkeys("\<S-F9>:SimpleFinderMarkSlice! line #2\<CR>", 'xt')
  call s:Check(s:all[:1] + s:all[3:4] + s:all[6:], 2)
  SimpleFinderMarkUndo
  SimpleFinderMarkCount! file 3:
  call s:Check(['c.txt:1'], 0)
  SimpleFinderMarkUndo
  call s:Check(s:all, 3)
  set nomagic
  for s:spec in ['', 'line', 'all 1', 'bad 1', '0', '-1', '+2', '#2', 'odd', ':', '2:1',
        \ '1:2:3', '1 2 3', '９', "1\n2", '9223372036854775808']
    call assert_false(simplefinder#CountMarks(s:spec), s:spec)
    call assert_match('Expected', getline('$'))
  endfor
  set magic
  SimpleFinderMarkCount 2|let g:injected = 1
  call assert_false(exists('g:injected'))
  call assert_false(simplefinder#SliceMarks('line ##2'))
  call assert_false(simplefinder#SliceMarks('file #2'))
  call assert_match('No groups match', getline('$'))
  call assert_false(simplefinder#CountMarks('1:'))
  call assert_false(simplefinder#CountMarks(':3', 1))
  call s:Check(s:all, 3)
  SimpleFinderMarkRedo
  call s:Check(['c.txt:1'], 0)
  SimpleFinderMarkUndo
  for [s:spec, s:keep, s:focus] in [
        \ ['003', [0, 1, 3], 2], [':2', [2, 4, 5, 6, 7], 1],
        \ ['line 2:3', [0, 1, 2, 3, 5], 3], ['file 3:', [0, 1, 2, 3, 4, 5, 6], 3],
        \ ['position 2', [1, 2, 3, 5], 2]]
    call assert_true(simplefinder#CountMarks(s:spec), s:spec)
    call s:Check(map(copy(s:keep), {_, i -> s:all[i]}), s:focus)
    SimpleFinderMarkUndo
    call s:Check(s:all, 3)
  endfor
  call feedkeys(":SimpleFinderMarkSlice! position 2\<CR>", 'xt')
  call assert_false(exists('g:stolen'))
  call s:Check(s:all[:2] + [s:all[4]] + s:all[6:], 1)
  call feedkeys(":SimpleFinderMarkUndo\<CR>", 'xt')
  call s:Check(s:all, 3)

  " An invalid spec, an empty result or keeping all rows preserves redo.
  set nomagic
  for s:spec in ['', 'all', 'bogus 1', 'file 2 3', 'line ODD', '0', '2:1', '2::0', "1\n2"]
    call assert_false(simplefinder#SliceMarks(s:spec), s:spec)
    call assert_match('Expected', getline('$'))
  endfor
  set magic
  SimpleFinderMarkSlice 1|let g:injected = 1
  call assert_false(exists('g:injected'))
  SimpleFinderMarkSlice! all :
  call assert_match('No marks at those positions', getline('$'))
  call assert_false(simplefinder#SliceMarks('99'))
  call assert_false(simplefinder#SliceMarks('file :'))
  call s:Check(s:all, 3)
  call feedkeys("\<S-F10>", 'xt')
  call s:Check(s:all[:2] + [s:all[4]] + s:all[6:], 1)
  SimpleFinderMarkUndo

  " A removed mark follows its group's first survivor. File and line
  " counts are independent, even across non-contiguous result slots.
  for [s:spec, s:keep, s:focus] in [
        \ ['1', [0, 2, 7], 0], ['-1', [4, 6, 7], 0],
        \ ['odd', [0, 2, 3, 6, 7], 2], ['file even', [1, 4, 5], 0],
        \ ['file 2:-2', [1, 3, 5], 1], ["file\t::3", [0, 2, 4, 7], 0],
        \ ['line 2', [1, 5], 0], ['line -1', [3, 4, 5, 6, 7], 0],
        \ ['position 2', [3, 5], 0], ['all 2:7:3', [1, 4], 0],
        \ ['all -3:', [5, 6, 7], 0]]
    call assert_true(simplefinder#SliceMarks(s:spec), s:spec)
    call s:Check(map(copy(s:keep), {_, i -> s:all[i]}), s:focus)
    SimpleFinderMarkUndo
    call s:Check(s:all, 3)
  endfor

  " Move the short snapshot ahead of the earlier, long one. Both
  " exported rows must retain the two spans from the last query.
  call feedkeys("\<S-Up>\<S-Up>:SimpleFinderMarkSlice 2\<CR>", 'xt')
  call s:Check(['a.txt:1', 'b.txt:1'], 0)
  call feedkeys("\<F4>", 'xt')
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  SimpleFinderMarkUndo
  call assert_match('8 marked', getline(1))
  call feedkeys("\<S-F10>\<C-q>", 'xt')
  cclose
  call assert_equal([5, 3], map(getqflist(), {_, row -> row.col}))
  call assert_equal([[[4, 7], [8, 11]], [[2, 5], [6, 9]]],
        \ map(getqflist(), {_, row -> row.user_data.matches}))

  " Keep distinct unnamed buffers separate. A removed source may be
  " renamed without changing changedtick, which must block the whole undo.
  enew
  call setline(1, ['tag one', 'tag two'])
  enew
  call setline(1, ['tag three', 'tag four'])
  enew
  file solo.txt
  call setline(1, 'tag five')
  SimpleFinderGrepBuffers! tag
  call feedkeys("\<F10>\<F4>:SimpleFinderMarkSlice 2\<CR>", 'xt')
  call assert_match('2 marked', getline(1))
  call assert_match('tag two', getline(4))
  call assert_match('tag four', getline(5))
  call win_execute(s:owner, 'file renamed.txt')
  SimpleFinderMarkUndo
  call assert_match('Buffer renamed', getline('$'))
  call assert_match('2 marked', getline(1))
  call win_execute(s:owner, 'file solo.txt')
  SimpleFinderMarkUndo
  call assert_match('5 marked', getline(1))
  SimpleFinderMarkCount file 2
  call assert_match('4 marked', getline(1))
  call win_execute(s:owner, 'file moved.txt')
  SimpleFinderMarkUndo
  call assert_match('Buffer renamed', getline('$'))
  call assert_match('4 marked', getline(1))
  call win_execute(s:owner, 'file solo.txt')
  SimpleFinderMarkUndo
  call assert_match('5 marked', getline(1))

  " Outside review, a colon is literal. Ctrl-F, register paste and
  " direct terminal paste never feed a command into the Ex prompt.
  call feedkeys("\<F4>:S", 'xt')
  call assert_match('> :S▁', getline(2))
  call feedkeys("\<C-u>\<F4>\<C-f>:SimpleFinderMarkSlice 1\<CR>", 'xt')
  call assert_match('> :SimpleFinderMarkSlice 1▁', getline(2))
  let @z = ':let g:injected=1'
  call feedkeys("\<C-u>\<F4>\<C-y>z", 'xt')
  call assert_match('> :let g:injected=1▁', getline(2))
  call feedkeys("\<C-u>\<F4>", 'xt')
  call setline('.', @z .. getline('.'))
  call simplefinder#OnPanelTextChanged()
  call assert_match('> :let g:injected=1▁', getline(2))
  call assert_false(exists('g:injected'))
  call assert_false(exists('g:stolen'))
  call assert_match('5 marked', getline(1))
  call feedkeys("\<C-u>\<F4>", 'xt')
  nnoremap <buffer> : <Cmd>let g:own = 1<CR>
  call feedkeys(':', 'xt')
  call assert_equal(1, get(g:, 'own', 0))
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
