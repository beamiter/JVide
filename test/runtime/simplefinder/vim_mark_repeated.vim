" Keep all snapshots in repeated groups, or only the singleton groups.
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
  call assert_equal(['file', 'line', 'position'], getcompletion('SimpleFinderMarkRepeated! ', 'cmdline'))
  call assert_false(simplefinder#RepeatedMarks())

  " Revisit the same columns with different spans. Hide every mark.
  SimpleFinderIGrep hit end
  call s:Wait('1 result')
  call feedkeys("\<F10>\<C-u>hit hit", 'xt')
  call s:Wait('1 marked.*2 results')
  call feedkeys("\<F10>\<C-u>hit", 'xt')
  call s:Wait('3 marked.*5 results')
  call feedkeys("\<F10>\<C-u>absent", 'xt')
  call s:Wait('8 marked.*0 results')
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call assert_false(simplefinder#RepeatedMarks('file'))
  call assert_equal('', maparg('<S-F2>', 'n'))
  call assert_equal('', maparg('<S-F3>', 'n'))
  call feedkeys("\<F4>" .. repeat("\<Down>", 4), 'xt')
  let s:all = ['a.txt:1', 'a.txt:1', 'b.txt:1', 'a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2', 'c.txt:1']
  let s:repeated = s:all[:3] + ['b.txt:1']
  let s:singles = ['a.txt:2', 'b.txt:2', 'c.txt:1']
  call s:Check(s:all, 4)
  call assert_match('Shift-F2 repeats.*Shift-F3 singles', getline('$'))
  call feedkeys("\<S-F2>", 'xt')
  call s:Check(s:repeated, 4)
  SimpleFinderMarkRepeated!
  call assert_match('No single marks', getline('$'))
  call assert_false(simplefinder#RepeatedMarks())
  call s:Check(s:repeated, 4)
  call feedkeys("\<S-F9>", 'xt')
  call s:Check(s:all, 4)
  SimpleFinderMarkRepeated wrong
  call assert_match('Choose file, line or position', getline('$'))
  call feedkeys("\<S-F10>", 'xt')
  call s:Check(s:repeated, 4)
  SimpleFinderMarkUndo
  call feedkeys("\<S-F3>", 'xt')
  call s:Check(s:singles, 0)
  SimpleFinderMarkRepeated
  call assert_match('No duplicate marks', getline('$'))
  call s:Check(s:singles, 0)
  SimpleFinderMarkUndo
  SimpleFinderMarkRepeated position
  call s:Check(s:repeated[1:], 3)
  SimpleFinderMarkUndo
  SimpleFinderMarkRepeated! position
  call s:Check(['a.txt:1'] + s:singles, 1)
  SimpleFinderMarkUndo
  call feedkeys(repeat("\<Down>", 3), 'xt')
  call assert_true(simplefinder#RepeatedMarks('file'))
  call s:Check(s:all[:-2], 6)
  SimpleFinderMarkUndo
  call s:Check(s:all, 7)
  call assert_true(simplefinder#RepeatedMarks('file', 1))
  call s:Check(['c.txt:1'], 0)
  SimpleFinderMarkUndo

  " Move the later b:1 before a:1. Replay from the zero-hit query.
  call feedkeys("\<Up>\<Up>\<S-Up>\<S-Up>\<S-F2>", 'xt')
  call s:Check(s:all[:2] + ['b.txt:1', 'a.txt:1'], 3)
  call feedkeys("\<F4>", 'xt')
  call assert_equal('', maparg('<S-F2>', 'n'))
  call assert_equal('', maparg('<S-F3>', 'n'))
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  SimpleFinderMarkUndo
  call assert_match('8 marked', getline(1))
  call feedkeys("\<S-F10>\<C-q>", 'xt')
  cclose
  call assert_equal([9, 5, 3, 3, 5], map(getqflist(), {_, row -> row.col}))
  call assert_equal([[[8, 15]], [[4, 11]], [[2, 9]], [[2, 5], [6, 9]], [[4, 7], [8, 11]]],
        \ map(getqflist(), {_, row -> row.user_data.matches}))

  " User mappings and aliases always take precedence. Multiple match
  " ranges in a single result do not count as multiple marks.
  nnoremap <S-F2> <Cmd>let g:own = 1<CR>
  nnoremap <S-F3> <Cmd>let g:single = 1<CR>
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call feedkeys("\<F10>\<F4>\<S-F2>\<S-F3>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own', 0), get(g:, 'single', 0)])
  call assert_notmatch('Shift-F[23]', getline('$'))
  nunmap <S-F2>
  nunmap <S-F3>
  call feedkeys("\<F4>", 'xt')
  nnoremap <buffer> <S-F2> <Cmd>let g:own = 2<CR>
  nnoremap <buffer> <S-F3> <Cmd>let g:single = 2<CR>
  call feedkeys("\<F4>\<S-F2>\<S-F3>\<F10>", 'xt')
  call assert_equal([2, 2], [get(g:, 'own', 0), get(g:, 'single', 0)])
  call assert_false(simplefinder#RepeatedMarks())
  call feedkeys("\<S-F9>\<F4>", 'xt')
  nunmap <buffer> <S-F2>
  nunmap <buffer> <S-F3>
  nnoremap <F14> <Nop>
  nnoremap <F15> <Nop>
  call feedkeys("\<F4>", 'xt')
  call assert_notmatch('SimpleFinderMarkRepeated', maparg('<S-F2>', 'n'))
  call assert_notmatch('SimpleFinderMarkRepeated', maparg('<S-F3>', 'n'))
  call assert_false(simplefinder#RepeatedMarks())
  call assert_match('No duplicate marks', getline('$'))
  SimpleFinderMarkRepeated file
  call feedkeys("\<C-l>", 'xt')
  lclose
  nunmap <F14>
  nunmap <F15>
  call assert_equal(s:owner, win_getid())
  call assert_equal(['a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2'],
        \ map(getloclist(0), {_, row -> bufname(row.bufnr) .. ':' .. row.lnum}))

  " Two unnamed buffers and one named buffer. Renaming an entirely
  " removed source also invalidates undo until the name is restored.
  enew
  call setline(1, ['token a', 'token b'])
  let s:one = bufnr()
  enew
  call setline(1, 'token c')
  enew
  file named.txt
  call setline(1, 'token solo')
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! token
  call feedkeys("\<F10>\<F4>", 'xt')
  call assert_match('Shift-F2 重复.*Shift-F3 单次', getline('$'))
  wincmd T
  call feedkeys("\<S-F2>", 'xt')
  call assert_match('没有重复标记', getline('$'))
  call assert_true(simplefinder#RepeatedMarks('file'))
  call assert_match('2 marked', getline(1))
  call assert_false(simplefinder#RepeatedMarks('file', 1))
  call assert_match('没有单次标记', getline('$'))
  call win_execute(s:owner, 'file renamed.txt')
  SimpleFinderMarkUndo
  call assert_match('Buffer renamed', getline('$'))
  call assert_match('2 marked', getline(1))
  call win_execute(s:owner, 'file named.txt')
  SimpleFinderMarkUndo
  call assert_match('4 marked', getline(1))
  call setbufline(s:one, 1, 'changed')
  SimpleFinderMarkRedo
  call assert_match('Buffer changed', getline('$'))
  call assert_false(simplefinder#RepeatedMarks('file'))
  call assert_match('4 marked', getline(1))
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
