" Undo and redo grep mark changes without rerunning the search.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase lines=30 columns=150
scriptencoding utf-8
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 60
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

function! s:Marks(count) abort
  call assert_equal(a:count, str2nr(matchstr(getline(1), '\d\+\ze marked')), getline(1))
endfunction

function! s:Review(rows) abort
  call assert_match('Review marks', getline(1))
  call s:Marks(len(a:rows))
  let rows = filter(getline(4, line('$') - 1), {_, text -> text =~# '^.\* '})
  call assert_equal(a:rows, map(rows, {_, text -> matchstr(text, '\w\.txt:\d\+')}))
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['中 hit hit', 'hit red', 'hit next'], 'a.txt')
  call writefile(['hit first', 'hit last'], 'b.txt')
  call writefile(repeat(['largeA largeB'], 4097) + ['largeA', 'largeA'], 'large.txt')
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  " F9 from the middle of a file follows its next surviving neighbor,
  " even on redo. Removing the tail should return to the previous file.
  call feedkeys("\<F10>\<F4>\<Down>\<Down>\<F9>", 'xt')
  call assert_match('b.txt:1:', getline('.'))
  call feedkeys("\<S-F9>", 'xt')
  call assert_match('a.txt:3:', getline('.'))
  call feedkeys("\<S-F10>", 'xt')
  call assert_match('b.txt:1:', getline('.'))
  call feedkeys("\<S-F9>\<Down>\<Down>\<F9>", 'xt')
  call assert_match('a.txt:3:', getline('.'))
  call feedkeys("\<S-F9>\<S-F10>", 'xt')
  call assert_match('a.txt:3:', getline('.'))
  call feedkeys("\<S-F9>\<F4>\<S-F9>", 'xt')
  call s:Marks(0)
  call assert_match('a.txt:1:', getline('.'))
  " Partial group additions must undo just the new marks. File removal
  " touches non-contiguous slots across both sides of the current row.
  call feedkeys("\<Down>\<Tab>\<Tab>\<Tab>\<F10>\<S-F9>", 'xt')
  call s:Marks(3)
  call assert_match('Shift-F9 undo.*Shift-F10 redo', getline('$'))
  call feedkeys("\<S-F10>\<F4>", 'xt')
  let s:all = ['a.txt:2', 'a.txt:3', 'b.txt:1', 'a.txt:1', 'b.txt:2']
  call s:Review(s:all)
  call feedkeys("\<Down>\<Down>\<Down>\<F9>", 'xt')
  call s:Review(['b.txt:1', 'b.txt:2'])
  SimpleFinderMarkUndo
  call s:Review(s:all)
  call assert_match('a.txt:1:', getline('.'))
  SimpleFinderMarkRedo
  call s:Review(['b.txt:1', 'b.txt:2'])
  call feedkeys("\<S-F9>\<S-Tab>\<Tab>", 'xt')
  call s:Review(['a.txt:2', 'a.txt:3', 'b.txt:2'])
  call feedkeys("\<S-F9>\<S-F9>\<F10>", 'xt')
  call s:Review([])
  call feedkeys("\<S-F9>", 'xt')
  call s:Review(s:all)
  call feedkeys("\<S-F10>", 'xt')
  call s:Review([])
  call feedkeys("\<S-F9>\<Esc>", 'xt')

  " Changing the query is independent of mark history. The same physical
  " line can have two different sets of byte ranges in the final export.
  call feedkeys("\<C-u>red\<S-F9>", 'xt')
  call assert_match('Search was still running', getline('$'))
  call s:Wait('5 marked.*1 result')
  call feedkeys("\<Tab>\<S-F9>\<C-u>absent", 'xt')
  call s:Wait('5 marked.*0 results')
  call feedkeys("\<S-F10>\<F4>", 'xt')
  call s:Review(s:all + ['a.txt:2'])
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal(s:all + ['a.txt:2'], map(getqflist(),
        \ {_, r -> fnamemodify(bufname(r.bufnr), ':t') .. ':' .. r.lnum}))
  call assert_equal([[[0,3]], [[0,3]], [[0,3]], [[4,7],[8,11]], [[0,3]], [[4,7]]],
        \ map(getqflist(), {_, r -> r.user_data.matches}))

  SimpleFinderResume
  call s:Wait('0 results')
  call feedkeys("\<S-F9>", 'xt')
  call assert_match('No mark change to undo', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call feedkeys("\<F9>\<S-F9>\<Tab>\<S-F10>", 'xt')
  call s:Marks(1)
  call assert_match('No mark change to redo', getline('$'))
  call feedkeys("\<F9>\<F6>b.txt\<CR>", 'xt')
  call s:Wait('2 results')
  call feedkeys("\<S-F9>\<S-F10>", 'xt')
  call s:Marks(0)
  call assert_match('No mark change to redo', getline('$'))
  call feedkeys("\<Esc>", 'xt')

  " Combining two queries can exceed the budget even with the project
  " result cap. Apply the entire clear, invalidate unreachable undo steps.
  let g:simplefinder_max_results = 5000
  SimpleFinderIGrep largeA
  call s:Wait('4099 results')
  call feedkeys("\<F10>\<C-u>largeB", 'xt')
  call s:Wait('4099 marked.*4097 results')
  call feedkeys("\<F10>\<F4>", 'xt')
  " Reject an edit too large to undo without discarding earlier history.
  call assert_false(simplefinder#UniqueMarks('file'))
  call assert_match('Too many rows for one undo step', getline('$'))
  call assert_false(simplefinder#SliceMarks('all 1'))
  call assert_match('Too many rows for one undo step', getline('$'))
  call assert_false(simplefinder#RepeatedMarks('line', 1))
  call assert_match('Too many rows for one undo step', getline('$'))
  call assert_false(simplefinder#CountMarks('1'))
  call assert_match('Too many rows for one undo step', getline('$'))
  call s:Marks(8196)
  call assert_false(simplefinder#SortMarks(1))
  call assert_match('Too many rows for one undo step', getline('$'))
  call assert_match('large.txt:1:', getline(4))
  call feedkeys("\<S-F9>", 'xt')
  call s:Marks(4099)
  call feedkeys("\<S-F10>", 'xt')
  " A slice dropping exactly 8,192 rows remains one reversible step.
  call assert_true(simplefinder#SliceMarks('all :4'))
  call s:Marks(4)
  SimpleFinderMarkUndo
  call s:Marks(8196)
  call feedkeys("\<F10>", 'xt')
  call s:Review([])
  call assert_match('Too many rows to undo', getline('$'))
  SimpleFinderMarkUndo
  call assert_match('No mark change to undo', getline('$'))
  call feedkeys("\<Esc>\<Esc>", 'xt')
  let g:simplefinder_max_results = 200

  " The whole batch is checked before restoring hidden live-buffer rows.
  " A failed replay must not move the history cursor.
  enew
  call setline(1, ['active blue', 'active blue'])
  let s:first = bufnr()
  enew
  call setline(1, 'active green')
  let s:second = bufnr()
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! active
  call feedkeys("\<F10>\<S-F9>blue", 'xt')
  call setbufvar(s:second, '&buflisted', 0)
  call feedkeys("\<S-F10>", 'xt')
  call assert_match('Buffer unavailable', getline('$'))
  call s:Marks(0)
  call setbufvar(s:second, '&buflisted', 1)
  call feedkeys("\<S-F10>", 'xt')
  call s:Marks(3)
  call assert_match('Shift-F9 撤销', getline('$'))
  call feedkeys("\<F4>\<F10>", 'xt')
  call setbufline(s:first, 1, 'changed')
  call feedkeys("\<S-F9>", 'xt')
  call assert_match('Buffer changed', getline('$'))
  call assert_match('标记复核.*0 marked', getline(1))
  call feedkeys("\<Esc>\<Esc>", 'xt')
  let g:simplefinder_terminal_ui = 0

  " Bound both the number of edits and the rows retained across all edits.
  enew
  call setline(1, repeat(['many'], 2000) + ['single'])
  SimpleFinderGrepBuffers! many
  call feedkeys(repeat("\<F10>", 5) .. repeat("\<S-F9>", 5), 'xt')
  call assert_match('No mark change to undo', getline('$'))
  call s:Marks(2000)
  call feedkeys("\<S-F10>", 'xt')
  call s:Marks(0)
  SimpleFinderGrepBuffers! single
  call feedkeys(repeat("\<Tab>", 65) .. repeat("\<S-F9>", 65), 'xt')
  call assert_match('No mark change to undo', getline('$'))
  call s:Marks(1)
  call feedkeys("\<F4>\<S-F10>\<S-F10>", 'xt')
  call assert_match('Review marks.*1 marked', getline(1))
  call feedkeys("\<S-F9>\<S-F9>", 'xt')
  call assert_match('Review marks.*1 marked', getline(1))

  " Global, local and equivalent function-key mappings take precedence.
  SimpleFinderLines
  for s:key in ['<S-F9>', '<S-F10>']
    call assert_equal('', maparg(s:key, 'n'))
  endfor
  nnoremap <S-F9> <Cmd>let g:own_undo = 1<CR>
  nnoremap <buffer> <S-F10> <Cmd>let g:own_redo = 1<CR>
  SimpleFinderGrepBuffers! single
  call feedkeys("\<Tab>\<S-F9>\<S-F10>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own_undo', 0), get(g:, 'own_redo', 0)])
  call assert_notmatch('Shift-F9', getline('$'))
  SimpleFinderMarkUndo
  call s:Marks(0)
  call assert_notmatch('Shift-F10', getline('$'))
  SimpleFinderMarkRedo
  call s:Marks(1)
  nunmap <S-F9>
  nunmap <buffer> <S-F10>
  nnoremap <F21> <Nop>
  nnoremap <buffer> <F22> <Nop>
  SimpleFinderGrepBuffers! single
  call assert_equal('<Nop>', maparg('<F21>', 'n'))
  call assert_equal('<Nop>', maparg('<F22>', 'n'))
  call assert_notmatch('SimpleFinderMark', maparg('<S-F9>', 'n') .. maparg('<S-F10>', 'n'))
  SimpleFinderMarkUndo
  call assert_match('No mark change to undo', getline('$'))
  call feedkeys("\<Esc>", 'xt')
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  execute 'cd ' .. fnameescape(s:repo)
  call delete(g:simplefinder_root, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
