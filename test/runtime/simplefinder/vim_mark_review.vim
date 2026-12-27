" Mark review shares the same ordered snapshots as quickfix and Ctrl-B.
set nocompatible encoding=utf-8 hidden nomore noswapfile lines=25 columns=150
scriptencoding utf-8
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 52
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

function! s:Rows() abort
  return map(filter(getline(4, line('$') - 1), {_, line -> line !=# ''}),
        \ {_, line -> matchstr(line, '\S\+\.txt:\d\+')})
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['中 hit hit', 'hit second', 'hit third'], 'a.txt')
  call writefile(['hit fourth', 'hit fifth'], 'b.txt')
  let g:simplefinder_terminal_ui = 1
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call assert_match('F4 复核标记', getline(3))
  call feedkeys("\<F4>", 'xt')
  call assert_match('请先用 Tab 标记', getline('$'))
  call feedkeys("\<Down>\<Tab>\<Tab>\<Tab>\<F10>", 'xt')
  " Mark order is now a2, a3, b1, a1, b2. Hide every result.
  call feedkeys("\<C-u>absent\<F4>", 'xt')
  call assert_match('Search was still running', getline('$'))
  call s:Wait('5 marked.*0 results')
  call feedkeys("\<Home>", 'xt')
  let s:original = getline(1, '$')
  SimpleFinderReview
  call assert_match('标记复核.*5 marked', getline(1))
  call assert_match('F4/Esc 返回.*F9 清除本文件.*F10 清除全部', getline(3))
  call assert_equal(['a.txt:2', 'a.txt:3', 'b.txt:1', 'a.txt:1', 'b.txt:2'], s:Rows())
  call assert_equal(2, len(filter(prop_list(7), {_, p -> p.type ==# 'sf_match'})))
  call feedkeys("\<End>\<Down>\<Down>\<Esc>", 'xt')
  call assert_equal(s:original, getline(1, '$'))
  call feedkeys("\<F4>\<Tab>\<Down>\<S-Tab>", 'xt')
  call assert_equal(['a.txt:3', 'a.txt:1', 'b.txt:2'], s:Rows())
  call assert_equal(4, line('.'))
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([['a.txt', 3], ['a.txt', 1], ['b.txt', 2]],
        \ map(getqflist(), {_, item -> [bufname(item.bufnr), item.lnum]}))
  call assert_equal([[4, 7], [8, 11]], getqflist()[1].user_data.matches)
  let g:simplefinder_terminal_ui = 0

  " Same physical line, two queries and two different sets of byte ranges.
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call feedkeys("\<Tab>\<F4>\<C-u>second", 'xt')
  call s:Wait('1 marked.*1 result')
  call feedkeys("\<Tab>\<F4>\<C-u>hit", 'xt')
  call s:Wait('2 marked.*5 results')
  call feedkeys("\<Down>\<Tab>\<F4>\<C-l>", 'xt')
  lclose
  call assert_equal([1, 2, 2], map(getloclist(0), {_, row -> row.lnum}))
  call assert_equal([[[4, 7], [8, 11]], [[4, 10]], [[0, 3]]],
        \ map(getloclist(0), {_, row -> row.user_data.matches}))

  " F9 clears the focused file even across non-contiguous marks. No action
  " may treat an emptied review as an implicit selection of the whole search.
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  let s:loc = getloclist(0, {'id': 0, 'changedtick': 0})
  SimpleFinderResume
  call s:Wait('5 results')
  call assert_notmatch('marked', getline(1))
  call feedkeys("\<Tab>\<Down>\<Down>\<Tab>\<F10>\<F4>\<Down>\<Down>\<F9>", 'xt')
  call assert_equal(['b.txt:1', 'b.txt:2'], s:Rows())
  call assert_match('b.txt:2:', getline('.'))
  call feedkeys("\<F10>\<Tab>\<C-q>\<C-l>\<CR>", 'xt')
  call assert_match('Review marks.*0 marked', getline(1))
  call assert_match('No marks', getline(4))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>\<Esc>", 'xt')
  call assert_equal(s:loc, getloclist(0, {'id': 0, 'changedtick': 0}))

  " A capped search may still contain explicitly chosen marks. Restoring
  " the source must restore its cap too, including the bulk-action guard.
  let g:simplefinder_max_results = 2
  SimpleFinderGrep hit
  call s:Wait('2/5 results')
  call feedkeys("\<Tab>\<F4>", 'xt')
  call assert_equal(['a.txt:1'], s:Rows())
  call feedkeys("\<F4>\<F10>", 'xt')
  call assert_match('1 marked.*2/5 results', getline(1))
  call assert_match('Incomplete results', getline('$'))
  call feedkeys("\<F4>\<F6>\<CR>", 'xt')
  call assert_match('Review marks', getline(1))
  call feedkeys("\<F6>b.txt\<CR>", 'xt')
  call s:Wait('2 results')
  call assert_notmatch('marked', getline(1))
  call assert_equal(['b.txt:1', 'b.txt:2'], s:Rows())
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_max_results = 200

  " Tree refresh retires the parked search before the next response.
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call feedkeys("\<Tab>\<F4>", 'xt')
  call writefile(['hit added'], 'c.txt')
  let g:simpletree_event = {'paths': [fnamemodify('c.txt', ':p')]}
  doautocmd User SimpleTreePathsChanged
  call feedkeys("\<F4>", 'xt')
  call s:Wait('1 marked.*6 results')
  call feedkeys("\<F4>\<Esc>", 'xt')
  call assert_match('6 results', getline(1))
  call feedkeys("\<Esc>", 'xt')

  " A local filter can settle synchronously. Preserve scrolled source and
  " query cursor. Fuzzy highlights from an older filter do not leak through.
  enew
  call setline(1, map(range(1, 50), {_, i -> 'sample row ' .. i}))
  let s:live = bufnr()
  SimpleFinderGrepBuffers! sample
  call feedkeys("row 2\<Tab>\<C-u>\<F4>\<F4>" .. repeat("\<Down>", 34), 'xt')
  let s:original = getline(1, '$')
  let s:position = line('.')
  call feedkeys("\<F4>", 'xt')
  call assert_match('Review marks.*1 marked', getline(1))
  call assert_equal([], filter(prop_list(4), {_, p -> p.type ==# 'sf_match'}))
  call feedkeys("\<F4>", 'xt')
  call assert_equal(s:original, getline(1, '$'))
  call assert_equal(s:position, line('.'))
  call feedkeys("zzz\<F4>", 'xt')
  call assert_match('Review marks.*1 marked', getline(1))
  call setbufline(s:live, 1, 'revision changed')
  call feedkeys("\<C-q>", 'xt')
  call assert_match('Buffer changed', getline('$'))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Tab>\<Esc>", 'xt')
  call assert_match('0 results', getline(1))
  call feedkeys("\<Esc>", 'xt')

  " The scratch buffer is shared with other sources. Respect both global
  " and buffer-local user mappings. The command still toggles the view.
  SimpleFinderLines
  call assert_equal('', maparg('<F4>', 'n'))
  nnoremap <F4> <Cmd>let g:own_key = 1<CR>
  SimpleFinderGrepBuffers sample
  call assert_notmatch('F4', getline(3))
  call feedkeys("\<Tab>\<F4>", 'xt')
  call assert_equal(1, get(g:, 'own_key', 0))
  SimpleFinderReview
  call assert_match('Review marks', getline(1))
  call assert_notmatch('F4', getline(3))
  nunmap <F4>
  nnoremap <buffer> <F4> <Cmd>SimpleFinderReview<CR>
  SimpleFinderLines
  call assert_equal('<Cmd>SimpleFinderReview<CR>', maparg('<F4>', 'n'))
  nunmap <buffer> <F4>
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
