" Reorder review rows without changing the query or its result list.
set nocompatible encoding=utf-8 hidden nomore noswapfile lines=25 columns=150
scriptencoding utf-8
let s:runtime = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:runtime)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 58
let g:simplefinder_debounce_ms = 100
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

function! s:Order(rows, focused) abort
  call assert_match('Review marks', getline(1))
  let rows = filter(getline(4, line('$') - 1), {_, text -> text =~# '^.\* '})
  call assert_equal(a:rows, map(rows, {_, text -> matchstr(text, '\w\.txt:\d\+')}))
  if !empty(a:rows)
    call assert_equal(a:focused + 4, line('.'))
    call assert_match(a:rows[a:focused], getline('.'))
  endif
endfunction

function! s:Locations(rows) abort
  return map(a:rows, {_, r -> fnamemodify(bufname(r.bufnr), ':t') .. ':' .. r.lnum})
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['猫 hit hit', 'hit second'], 'a.txt')
  call writefile(['hit third', 'hit fourth'], 'b.txt')
  edit a.txt
  let s:owner = win_getid()
  call assert_false(simplefinder#MoveMark(-1))
  SimpleFinderIGrep hit
  call s:Wait('4 results')
  call assert_equal('', maparg('<S-Up>', 'n'))
  call feedkeys("\<F10>\<Down>\<Left>", 'xt')
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call assert_false(simplefinder#MoveMark(1))
  call feedkeys("\<F4>", 'xt')
  call assert_match('Shift+↑↓ move', getline(1))
  let s:original = ['a.txt:1', 'a.txt:2', 'b.txt:1', 'b.txt:2']
  let s:first = ['a.txt:2', 'a.txt:1', 'b.txt:1', 'b.txt:2']
  let s:second = ['a.txt:2', 'b.txt:1', 'a.txt:1', 'b.txt:2']
  call assert_false(simplefinder#MoveMark(-1))
  call assert_false(simplefinder#MoveMark(2))
  call feedkeys("\<S-Down>\<S-Down>", 'xt')
  call s:Order(s:second, 2)
  call assert_equal(2, len(filter(prop_list(6), {_, p -> p.type ==# 'sf_match'})))
  " Removing a file now touches non-contiguous slots. Restore the exact
  " ordering, then replay moves independently of the mark/unmark edit.
  call feedkeys("\<F9>", 'xt')
  call s:Order(['b.txt:1', 'b.txt:2'], 1)
  call feedkeys("\<S-F9>", 'xt')
  call s:Order(s:second, 2)
  call feedkeys("\<S-F9>", 'xt')
  call s:Order(s:first, 1)
  call feedkeys("\<S-F9>", 'xt')
  call s:Order(s:original, 0)
  call feedkeys("\<S-Up>\<S-F10>\<S-F10>", 'xt')
  call s:Order(s:second, 2)
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  call assert_equal('', maparg('<S-Down>', 'n'))

  " A move can be replayed while the query hides both affected rows.
  call feedkeys("\<C-u>second\<S-F9>", 'xt')
  call assert_match('Search was still running', getline('$'))
  call s:Wait('4 marked.*1 result')
  SimpleFinderMarkUndo
  call feedkeys("\<F4>", 'xt')
  call s:Order(s:first, 0)
  call feedkeys("\<Esc>\<S-F10>\<Tab>\<F4>" .. repeat("\<Down>", 4), 'xt')
  call assert_false(simplefinder#MoveMark(1))
  call feedkeys("\<S-Up>", 'xt')
  let s:export = ['a.txt:2', 'b.txt:1', 'a.txt:1', 'a.txt:2', 'b.txt:2']
  call s:Order(s:export, 3)
  call feedkeys("\<Esc>\<C-q>", 'xt')
  cclose
  call assert_equal(s:export, s:Locations(getqflist()))
  call assert_equal([[[0,3]], [[0,3]], [[4,7],[8,11]], [[4,10]], [[0,3]]],
        \ map(getqflist(), {_, r -> r.user_data.matches}))

  " An empty review cannot swap. Undo the clear, then move past a
  " pending redo branch. The new order applies to location lists too.
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call feedkeys("\<F10>\<F4>\<F10>", 'xt')
  call assert_false(simplefinder#MoveMark(1))
  call s:Order([], 0)
  SimpleFinderMarkUndo
  SimpleFinderMarkDown
  SimpleFinderMarkRedo
  call assert_match('No mark change to redo', getline('$'))
  call s:Order(s:first, 1)
  SimpleFinderMarkUp
  call s:Order(s:original, 0)
  call feedkeys("\<S-F9>\<C-l>", 'xt')
  lclose
  call assert_equal(s:owner, win_getid())
  call assert_equal(s:first, s:Locations(getloclist(0)))

  " A tree event can end review while the editor has focus. Uninstall
  " review keys only in the panel and keep the ordering across refresh.
  SimpleFinderIGrep hit
  call s:Wait('4 results')
  call feedkeys("\<F10>\<F4>\<S-Down>", 'xt')
  let s:panel = win_getid()
  call win_gotoid(s:owner)
  nnoremap <buffer> <S-Up> <Nop>
  call assert_false(simplefinder#MoveMark(-1))
  let g:simpletree_event = {'paths': [fnamemodify('b.txt', ':p')]}
  doautocmd User SimpleTreePathsChanged
  call assert_equal(s:owner, win_getid())
  call assert_equal('<Nop>', maparg('<S-Up>', 'n'))
  nunmap <buffer> <S-Up>
  call win_gotoid(s:panel)
  call assert_equal('', maparg('<S-Up>', 'n'))
  call s:Wait('4 marked.*4 results')
  call feedkeys("\<F4>", 'xt')
  call s:Order(s:first, 0)
  call feedkeys("\<Esc>\<Esc>", 'xt')

  " Only two rows are swapped at a time. The 64-step limit applies to
  " moves, and undo restores the original viewport at a page boundary.
  enew
  call setline(1, map(range(1, 100), {_, i -> printf('sample %03d', i)}))
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! sample
  call feedkeys("\<F10>" .. repeat("\<Down>", 35), 'xt')
  let s:search = [line('.'), getline(2, line('$') - 1)]
  call feedkeys("\<F4>", 'xt')
  call assert_match('Shift+↑↓ 移动', getline(1))
  let s:page = line('$') - 4
  call feedkeys(repeat("\<S-Down>", s:page - 1), 'xt')
  let s:bottom = [line('.'), getline(4, line('$') - 1)]
  call feedkeys("\<S-Down>", 'xt')
  call assert_match('sample 001', getline('.'))
  call assert_match('sample 003', getline(4))
  call feedkeys("\<S-F9>", 'xt')
  call assert_equal(s:bottom, [line('.'), getline(4, line('$') - 1)])
  call feedkeys(repeat("\<S-Down>", 71 - s:page) .. repeat("\<S-F9>", 65), 'xt')
  call assert_match('No mark change to undo', getline('$'))
  call assert_match('sample 001', getline('.'))
  call assert_equal(10, line('.'))
  call feedkeys(repeat("\<S-F10>", 64) .. "\<Esc>", 'xt')
  call assert_equal(s:search, [line('.'), getline(2, line('$') - 1)])
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal(range(2, 71) + [1] + range(72, 100), map(getqflist(), {_, r -> r.lnum}))
  let g:simplefinder_terminal_ui = 0

  " Check both participating live buffers before move, undo and redo.
  enew
  call setline(1, 'paired left')
  let s:left = bufnr()
  enew
  call setline(1, 'paired right')
  let s:right = bufnr()
  SimpleFinderGrepBuffers! paired
  call feedkeys("\<F10>\<F4>", 'xt')
  call setbufvar(s:right, '&buflisted', 0)
  call assert_false(simplefinder#MoveMark(1))
  call assert_match('Buffer unavailable', getline('$'))
  call setbufvar(s:right, '&buflisted', 1)
  call assert_true(simplefinder#MoveMark(1))
  call setbufvar(s:left, '&buflisted', 0)
  SimpleFinderMarkUndo
  call assert_match('Buffer unavailable', getline('$'))
  call assert_match('paired right', getline(4))
  call setbufvar(s:left, '&buflisted', 1)
  SimpleFinderMarkUndo
  call assert_match('paired left', getline(4))
  call setbufline(s:right, 1, 'changed')
  SimpleFinderMarkRedo
  call assert_match('Buffer changed', getline('$'))
  call assert_match('paired left', getline(4))
  call assert_false(simplefinder#MoveMark(1))
  call feedkeys("\<Esc>\<Esc>", 'xt')

  " A second split must not steal a live panel. Moving the panel to its
  " own tab changes its window ID but the very first mapping must work.
  enew
  call setline(1, ['shifted one', 'shifted two', 'shifted three'])
  let s:owner = win_getid()
  for s:key in ["\<S-Down>", "\<S-F9>", "\<F4>"]
    SimpleFinderGrepBuffers! shifted
    call feedkeys("\<F10>\<F4>", 'xt')
    let s:panel = win_getid()
    let s:panel_buf = bufnr()
    split
    call assert_false(simplefinder#MoveMark(1))
    SimpleFinderMarkUndo
    call assert_match('3 marked', getline(1))
    close
    call assert_equal(s:panel, win_getid())
    if s:key ==# "\<S-F9>"
      SimpleFinderMarkDown
      call assert_match('shifted two', getline(4))
    endif
    wincmd T
    call assert_notequal(s:panel, win_getid())
    call assert_equal(s:panel_buf, bufnr())
    call feedkeys(s:key, 'xt')
    if s:key ==# "\<F4>"
      call assert_notmatch('Review marks', getline(1))
    else
      call assert_equal(s:key ==# "\<S-Down>" ? 5 : 4, line('.'))
      call assert_match('shifted one', getline('.'))
    endif
    call feedkeys("\<C-c>", 'xt')
    tabclose
    call assert_equal(s:owner, win_getid())
  endfor

  " Existing mappings continue to own shifted arrows. The commands still work.
  nnoremap <S-Up> <Cmd>let g:own_up = 1<CR>
  SimpleFinderGrepBuffers! sample
  nnoremap <buffer> <S-Down> <Cmd>let g:own_down = 1<CR>
  call feedkeys("\<F10>\<F4>\<S-Up>\<S-Down>", 'xt')
  call assert_notmatch('Shift+', getline(1))
  call assert_equal([1, 1], [get(g:, 'own_up', 0), get(g:, 'own_down', 0)])
  SimpleFinderMarkDown
  call assert_match('sample 002', getline(4))
  SimpleFinderLines
  call assert_match('own_up', maparg('<S-Up>', 'n'))
  call assert_match('own_down', maparg('<S-Down>', 'n'))
  call feedkeys("\<Esc>", 'xt')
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
