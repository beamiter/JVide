" Whole-file and whole-query marks use completed rows in first-mark order.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase columns=150 lines=28
scriptencoding utf-8
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 62
let g:simplefinder_debounce_ms = 80
let g:simplefinder_root = tempname()
call mkdir(g:simplefinder_root .. '/left', 'p')
call mkdir(g:simplefinder_root .. '/right', 'p')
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

function! s:Rows(rows) abort
  return map(copy(a:rows), {_, row -> [fnamemodify(bufname(row.bufnr), ':.'), row.lnum]})
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['中 hit hit', 'hit 2', 'hit note'], 'left/a.txt')
  call writefile(['hit 4', 'hit 5'], 'right/a.txt')
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call assert_match('F9 mark file.*F10 mark all', getline(3))
  call feedkeys("\<Tab>", 'xt')
  let s:cursor = line('.')
  call feedkeys("\<F9>", 'xt')
  call s:Marks(3)
  call assert_equal(s:cursor, line('.'))
  call feedkeys("\<F10>", 'xt')
  call s:Marks(5)
  call feedkeys("\<F9>", 'xt')
  call s:Marks(2)
  call feedkeys("\<Tab>\<F9>", 'xt')
  call s:Marks(5)
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([['right/a.txt', 1], ['right/a.txt', 2], ['left/a.txt', 2],
        \ ['left/a.txt', 1], ['left/a.txt', 3]], s:Rows(getqflist()))
  call assert_equal([[4, 7], [8, 11]], getqflist()[3].user_data.matches)

  " The same physical line can match two searches at different columns.
  " Toggling a filtered set must leave its old marked ranges intact.
  let g:simplefinder_terminal_ui = 1
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call assert_match('F9 标记本文件.*F10 标记全部', getline(3))
  call feedkeys("\<F9>\<C-u>note\<F10>", 'xt')
  call s:Marks(3)
  call s:Wait('1 result')
  call s:Marks(3)
  call feedkeys("\<F10>", 'xt')
  call s:Marks(4)
  call feedkeys("\<F10>\<C-l>", 'xt')
  lclose
  call assert_equal([['left/a.txt', 1], ['left/a.txt', 2], ['left/a.txt', 3]], s:Rows(getloclist(0)))
  call assert_equal([[0, 3]], getloclist(0)[2].user_data.matches)
  let g:simplefinder_terminal_ui = 0

  " A cap can split a file. Neither group operation should silently mark
  " only the first few rows or remove explicit individual selections.
  let g:simplefinder_max_results = 2
  SimpleFinderIGrep hit
  call s:Wait('2/5 results')
  call feedkeys("\<F9>\<F10>", 'xt')
  call s:Marks(0)
  call assert_match('Incomplete results', getline('$'))
  call feedkeys("\<Tab>\<F9>\<F10>", 'xt')
  call s:Marks(1)
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([['left/a.txt', 1]], s:Rows(getqflist()))
  let g:simplefinder_max_results = 200

  " Two unnamed buffers are two files. Local filtering must settle before
  " F10, even when the last character of the filter arrives in the same burst.
  enew
  call setline(1, ['match alpha', 'match red', 'match alpha'])
  let s:first = bufnr()
  enew
  call setline(1, ['match omega', 'match red'])
  let s:second = bufnr()
  SimpleFinderGrepBuffers! match
  call feedkeys("\<F9>", 'xt')
  call s:Marks(3)
  call feedkeys("red\<F10>", 'xt')
  call s:Marks(4)
  call feedkeys("\<F10>", 'xt')
  call s:Marks(2)
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([[s:first, 1], [s:first, 3]], map(getqflist(), {_, row -> [row.bufnr, row.lnum]}))

  SimpleFinderResume
  call feedkeys("\<C-u>\<F10>\<F10>", 'xt')
  call s:Marks(0)
  call setbufline(s:second, 1, 'changed')
  call feedkeys("\<F10>", 'xt')
  call s:Marks(0)
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<F9>", 'xt')
  call s:Marks(3)
  call feedkeys("\<F10>", 'xt')
  call s:Marks(3)
  call feedkeys("\<Esc>", 'xt')

  " The maximum complete GrepBuffers collection includes off-screen rows.
  enew
  call setline(1, repeat(['2000 rows'], 2000))
  let s:large = bufnr()
  SimpleFinderGrepBuffers! 2000 rows
  call feedkeys("\<F9>", 'xt')
  call s:Marks(2000)
  call feedkeys("\<F4>", 'xt')
  call assert_match('Review marks.*2000 marked', getline(1))
  call feedkeys("\<F10>\<Esc>", 'xt')
  call s:Marks(0)
  call assert_match('2000 results', getline(1))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderGrepBuffers! 2000 rows
  call setbufvar(s:large, '&buflisted', 0)
  call feedkeys("\<F10>", 'xt')
  call s:Marks(0)
  call assert_match('Buffer unavailable', getline('$'))
  call feedkeys("\<Esc>", 'xt')

  " The panel buffer is shared. Leave unrelated pickers and custom bindings alone.
  SimpleFinderFiles
  call s:Wait('2 results')
  for s:key in ['<F9>', '<F10>']
    call assert_false(get(maparg(s:key, 'n', 0, 1), 'buffer', 0))
  endfor
  call feedkeys("\<Esc>", 'xt')
  nnoremap <F9> <Cmd>let g:own_file = 1<CR>
  SimpleFinderGrep hit
  call s:Wait('5 results')
  nnoremap <buffer> <F10> <Cmd>let g:own_all = 1<CR>
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call assert_notmatch('F9\|F10', getline(3))
  call feedkeys("\<F9>\<F10>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own_file', 0), get(g:, 'own_all', 0)])
  call s:Marks(0)
  call simplefinder#MarkGrep(1)
  call s:Marks(3)
  call simplefinder#MarkGrep(0)
  call s:Marks(5)
  nunmap <buffer> <F10>
  nunmap <F9>
  call feedkeys("\<Esc>", 'xt')

  " A controllable stream keeps the final response behind a gate. Group
  " operations never replay against the eventual rows and cancel a queued
  " export. An inexact total also blocks marking, even without capped=true.
  SimpleFinderStop
  let g:simplefinder_daemon_path = g:simplefinder_root .. '/fixture'
  call writefile(['#!/usr/bin/env python3', 'import json, pathlib, signal, sys, time',
        \ 'def stop(sig, frame): time.sleep(.15); sys.exit(0)',
        \ 'signal.signal(signal.SIGTERM, stop)',
        \ 'def send(**fields): print(json.dumps(dict(id=i, **fields)), flush=True)',
        \ 'for line in sys.stdin:',
        \ '    req = json.loads(line)',
        \ '    i = req.get("id", 0)',
        \ '    if req["type"] == "ping":',
        \ '        send(type="pong", protocol_version=4, capabilities={"stream": True})',
        \ '    if req["type"] != "grep": continue',
        \ '    pattern = req["pattern"]',
        \ '    rows = [dict(path="left/a.txt", lnum=n, col=1, text="hit") for n in (2,3)]',
        \ '    if pattern == "partial":',
        \ '        send(type="grep_result", items=rows[:1], done=False, total=1)',
        \ '    if pattern in ("partial", "waiting", "cancelled"):',
        \ '        gate = pathlib.Path(req["root"]) / pattern',
        \ '        for _ in range(500):',
        \ '            if gate.exists(): break',
        \ '            time.sleep(.01)',
        \ '    send(type="grep_result", items=rows, done=True, capped=False,',
        \ '         total=3 if pattern == "missing" else 2, total_exact=pattern != "inexact")'],
        \ g:simplefinder_daemon_path)
  call setfperm(g:simplefinder_daemon_path, 'rwx------')
  SimpleFinderIGrep partial
  for s:i in range(300)
    if getline(1) =~# '1 result.*searching' | break | endif
    sleep 10m
  endfor
  call assert_match('1 result.*searching', getline(1))
  call feedkeys("\<F9>\<F10>", 'xt')
  call s:Marks(0)
  call assert_match('Search was still running', getline('$'))
  " Review cannot park a partial batch or run on the later final response.
  call feedkeys("\<Tab>\<F4>", 'xt')
  call s:Marks(1)
  call assert_match('1 result.*searching', getline(1))
  call assert_match('Search was still running', getline('$'))
  " History never replays later against a different streamed snapshot.
  call feedkeys("\<S-F9>", 'xt')
  call s:Marks(1)
  call assert_match('Search was still running', getline('$'))
  call writefile([], 'partial')
  call s:Wait('2 results')
  call s:Marks(1)
  call feedkeys("\<S-F9>", 'xt')
  call s:Marks(0)
  call feedkeys("\<F9>", 'xt')
  call s:Marks(2)
  call feedkeys("\<Esc>", 'xt')

  let s:prior = getqflist({'id': 0, 'changedtick': 0})
  SimpleFinderGrep waiting
  call feedkeys("\<C-q>\<F10>\<C-q>\<F4>", 'xt')
  call writefile([], 'waiting')
  call s:Wait('2 results')
  call s:Marks(0)
  call assert_equal(s:prior, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderIGrep cancelled
  call feedkeys("\<F9>\<Esc>", 'xt')
  call writefile([], 'cancelled')
  for s:pattern in ['inexact', 'missing']
    execute 'SimpleFinderGrep ' .. s:pattern
    call s:Wait('results')
    call feedkeys("\<F10>\<F9>", 'xt')
    call s:Marks(0)
    call assert_match('Incomplete results', getline('$'))
    call feedkeys("\<Esc>", 'xt')
  endfor

  " A new panel may open before the previous daemon has finished exiting.
  " Only the replacement's handshake can release its first search.
  for s:command in ['SimpleFinderStop', 'SimpleFinderRestart']
    execute s:command
    SimpleFinderIGrep complete
    call s:Wait('2 results')
    call s:Marks(0)
    call feedkeys("\<F9>", 'xt')
    call s:Marks(2)
    call feedkeys("\<F10>", 'xt')
    call s:Marks(0)
    call feedkeys("\<Esc>", 'xt')
  endfor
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
