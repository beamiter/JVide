" Keep one complete snapshot per address, in the current export order.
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

function! s:Spans() abort
  return len(filter(prop_list(line('.')), {_, p -> p.type ==# 'sf_match'}))
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['甲 hit hit end', 'next hit'], 'a.txt')
  call writefile(['B hit hit', 'B hit'], 'b.txt')
  edit a.txt
  let s:owner = win_getid()
  call assert_equal(['file', 'line', 'position'], getcompletion('SimpleFinderMarkUnique ', 'cmdline'))
  call assert_equal(['position'], getcompletion('SimpleFinderMarkUnique! po', 'cmdline'))
  call assert_false(simplefinder#UniqueMarks())

  " a:1 has snapshots starting at byte 9, then two different matches
  " starting at byte 5. b:1 has two snapshots at byte 3.
  SimpleFinderIGrep hit end
  call s:Wait('1 result')
  call feedkeys("\<F10>\<C-u>hit hit", 'xt')
  call s:Wait('1 marked.*2 results')
  call feedkeys("\<F10>\<C-u>hit", 'xt')
  call s:Wait('3 marked.*4 results')
  call feedkeys("\<F10>", 'xt')
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call assert_false(simplefinder#UniqueMarks('file', 1))
  call assert_equal('', maparg('<S-F6>', 'n'))
  call feedkeys("\<F4>" .. repeat("\<Down>", 3), 'xt')
  let s:all = ['a.txt:1', 'a.txt:1', 'b.txt:1', 'a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2']
  let s:first = ['a.txt:1', 'b.txt:1', 'a.txt:2', 'b.txt:2']
  let s:last = ['a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2']
  call s:Check(s:all, 3)
  call assert_equal(2, s:Spans())
  call assert_match('Shift-F6 unique', getline(3))
  call feedkeys("\<S-F6>", 'xt')
  call s:Check(s:first, 0)
  call assert_equal(1, s:Spans())
  call assert_false(simplefinder#UniqueMarks())
  call assert_match('No duplicate marks', getline('$'))
  call feedkeys("\<S-F9>", 'xt')
  call s:Check(s:all, 3)
  call assert_equal(2, s:Spans())
  " Invalid input must not truncate the redo branch. Follow the newly
  " focused duplicate to the retained b:1 instead of the old a:1.
  SimpleFinderMarkUnique wrong
  call assert_match('Choose file, line or position', getline('$'))
  call feedkeys("\<Down>\<Down>\<S-F10>", 'xt')
  call s:Check(s:first, 1)
  call assert_equal(1, s:Spans())
  SimpleFinderMarkUndo
  SimpleFinderMarkUnique! line
  call s:Check(s:last, 0)
  call assert_equal(2, s:Spans())
  SimpleFinderMarkUnique! file
  call s:Check(['a.txt:2', 'b.txt:2'], 0)
  call feedkeys("\<S-F9>\<S-F9>", 'xt')
  call s:Check(s:all, 3)
  call assert_true(simplefinder#UniqueMarks('position', 1))
  call s:Check(['a.txt:1'] + s:last, 1)
  call assert_equal(2, s:Spans())
  SimpleFinderMarkUndo

  " Make the narrower first match precede the longer match at the same
  " column. Keep that exact snapshot and replay from a zero-hit filter.
  call feedkeys("\<S-F4>\<S-Up>", 'xt')
  SimpleFinderMarkUnique position
  call s:Check(['a.txt:1'] + s:last, 0)
  call assert_equal(2, s:Spans())
  call feedkeys("\<F4>", 'xt')
  call assert_equal('', maparg('<S-F6>', 'n'))
  " b:1 kept the earlier snapshot for 'hit hit', not the visible 'hit'.
  let s:search[1][4] = substitute(s:search[1][4], '\*', ' ', '')
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  call feedkeys("\<C-u>absent", 'xt')
  call s:Wait('5 marked.*0 results')
  SimpleFinderMarkUndo
  call assert_match('7 marked', getline(1))
  call feedkeys("\<S-F10>\<C-q>", 'xt')
  cclose
  call assert_equal([5, 9, 6, 3, 3], map(getqflist(), {_, row -> row.col}))
  call assert_equal([[[4, 7], [8, 11]], [[8, 15]], [[5, 8]], [[2, 9]], [[2, 5]]],
        \ map(getqflist(), {_, row -> row.user_data.matches}))

  " Empty review, local/global mappings and aliases, and the location list.
  nnoremap <S-F6> <Cmd>let g:own = 1<CR>
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call feedkeys("\<F10>\<F4>\<S-F6>", 'xt')
  call assert_equal(1, get(g:, 'own', 0))
  call assert_notmatch('Shift-F6', getline(3))
  nunmap <S-F6>
  call feedkeys("\<F4>", 'xt')
  nnoremap <buffer> <S-F6> <Cmd>let g:own = 2<CR>
  call feedkeys("\<F4>\<S-F6>\<F10>", 'xt')
  call assert_equal(2, get(g:, 'own', 0))
  call assert_false(simplefinder#UniqueMarks('file'))
  call feedkeys("\<S-F9>\<F4>", 'xt')
  nunmap <buffer> <S-F6>
  nnoremap <F18> <Nop>
  call feedkeys("\<F4>", 'xt')
  call assert_notmatch('SimpleFinderMarkUnique', maparg('<S-F6>', 'n'))
  SimpleFinderMarkUnique file
  call feedkeys("\<C-l>", 'xt')
  lclose
  nunmap <F18>
  call assert_equal(s:owner, win_getid())
  call assert_equal(['a.txt:1', 'b.txt:1'], map(getloclist(0), {_, row -> bufname(row.bufnr) .. ':' .. row.lnum}))

  " Separate unnamed buffers at identical columns. Only file scope
  " removes rows. Validate even a buffer with just one surviving mark.
  enew
  call setline(1, ['token a', 'token b'])
  let s:one = bufnr()
  enew
  call setline(1, ['token c', 'token d'])
  let s:two = bufnr()
  enew
  file named.txt
  call setline(1, 'token solo')
  let s:solo = bufnr()
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! token
  call feedkeys("\<F10>\<F4>", 'xt')
  call assert_match('Shift-F6 去重', getline(3))
  call assert_false(simplefinder#UniqueMarks('position'))
  call assert_false(simplefinder#UniqueMarks())
  call win_execute(s:owner, 'file renamed.txt')
  call assert_false(simplefinder#UniqueMarks('file'))
  call assert_match('Buffer renamed', getline('$'))
  call win_execute(s:owner, 'file named.txt')
  SimpleFinderMarkUnique! file
  call assert_match('3 marked', getline(1))
  call assert_match('token b', getline('.'))
  call setbufvar(s:solo, '&buflisted', 0)
  SimpleFinderMarkUndo
  call assert_match('Buffer unavailable', getline('$'))
  call assert_match('3 marked', getline(1))
  call setbufvar(s:solo, '&buflisted', 1)
  SimpleFinderMarkUndo
  call assert_match('5 marked', getline(1))
  call setbufline(s:two, 1, 'changed')
  SimpleFinderMarkRedo
  call assert_match('Buffer changed', getline('$'))
  call assert_match('5 marked', getline(1))
  call feedkeys("\<C-c>", 'xt')
  SimpleFinderGrepBuffers! token
  call feedkeys("\<F10>\<F4>", 'xt')
  wincmd T
  SimpleFinderMarkUnique! file
  call feedkeys("\<S-F9>\<S-F10>\<C-q>", 'xt')
  call assert_equal([[s:one, 2], [s:two, 2], [s:solo, 1]], map(getqflist(), {_, r -> [r.bufnr, r.lnum]}))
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
