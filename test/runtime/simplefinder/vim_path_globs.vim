" Session globs narrow an existing search without editing its prompt.
set nocompatible encoding=utf-8 hidden nomore noswapfile columns=150 lines=30
scriptencoding utf-8
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 60
let g:simplefinder_include_globs = ['*.rs', '*.md']
let g:simplefinder_exclude_globs = ['*.generated.rs']
let g:simplefinder_root = tempname()
call mkdir(g:simplefinder_root .. '/src/目录 1', 'p')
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

function! s:Glob(pattern, expected) abort
  call assert_match('F6 glob', getline(3))
  call feedkeys("\<F6>" .. a:pattern .. "\<CR>", 'xt')
  call s:Wait(a:expected)
endfunction

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  for s:path in ['a.rs', 'src/a.md', 'src/a.rs', 'src/目录 1/a.rs', 'src/a.txt', 'src/a.generated.rs']
    call writefile(['fn cart() {}'], s:path)
  endfor
  edit a.rs
  setlocal filetype=rust
  SimpleFinderFiles a:1:2
  call s:Wait('4 results')
  call feedkeys("\<Tab>\<Left>", 'xt')
  call assert_match('1 marked', getline(1))
  let s:prompt = getline(2)
  call s:Glob('src/**', '3 results')
  call assert_notmatch('marked', getline(1))
  call assert_equal(s:prompt, getline(2))
  call assert_match('(1) +src/', getline(3))
  call s:Glob('+*.rs', '2 results')
  call s:Glob('*.rs', '2 results')
  call assert_match('(2)', getline(3))
  call s:Glob('!src/目录 1/**', '1 result')
  call assert_match('src/a.rs', getline(4))
  call assert_match('(3) !src/目录 1/', getline(3))
  call assert_equal(['*.rs', '*.md'], g:simplefinder_include_globs)
  call assert_equal(['*.generated.rs'], g:simplefinder_exclude_globs)
  let s:lines = getline(1, 4)
  call feedkeys("\<F6>ignored\<C-u>\<CR>", 'xt')
  call feedkeys("\<F6>\<CR>", 'xt')
  call assert_equal(s:lines, getline(1, 4))

  " Cycling away hides these filters. Cycling back and resuming must
  " restore the original configured lists even if the defaults change.
  let g:simplefinder_include_globs = ['*.txt']
  call feedkeys("\<S-Right>", 'xt')
  call assert_false(get(maparg('<F6>', 'n', 0, 1), 'buffer', 0))
  call assert_notmatch('glob', getline(3))
  call feedkeys("\<S-Left>", 'xt')
  call s:Wait('1 result')
  call assert_match('src/a.rs', getline(4))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:Wait('1 result')
  call assert_match('src/a.rs', getline(4))
  call assert_match('a:1:2', getline(2))
  call s:Glob('-', '4 results')
  call assert_notmatch('src/', getline(3))
  call s:Glob('*.txt', '0 results')
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderFiles
  call s:Wait('1 result')
  call assert_match('src/a.txt', getline(4))
  call feedkeys("\<Esc>", 'xt')

  let g:simplefinder_include_globs = ['*.rs', '*.md']
  SimpleFinderIGrep
  call s:Glob('*.rs', '0 results')
  call feedkeys("cart\<C-]>", 'xt')
  call s:Wait('3 results')
  call s:Glob('!src/**', '1 result')
  call assert_match('cart.*\[word\]', getline(2))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:Wait('1 result')
  call assert_match('cart.*\[word\]', getline(2))
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal(['a.rs'], map(getqflist(), {_, row -> bufname(row.bufnr)}))

  for s:cmd in ['SimpleFinderGrep', 'SimpleFinderSymbols']
    execute s:cmd .. ' cart'
    call s:Wait('4 results')
    call s:Glob('src/目录 1/**', '1 result')
    call assert_match('目录 1/a.rs', getline(4))
    call s:Glob('!', '1 result')
    call assert_match('Invalid path glob', getline('$'))
    call s:Glob('[invalid', 'error')
    call assert_match('invalid include glob', getline(4))
    call assert_notmatch('目录 1/a.rs', join(getline(4, '$')))
    call s:Glob('-', '4 results')
    call feedkeys("\<Esc>", 'xt')
  endfor

  " Respect an existing mapping. A custom binding can call the same action.
  nnoremap <F6> :let g:user_f6 = 1<CR>
  SimpleFinderFiles
  call s:Wait('4 results')
  call assert_notmatch('F6', getline(3))
  call feedkeys("\<F6>", 'xt')
  call assert_equal(1, get(g:, 'user_f6', 0))
  nnoremap <buffer> <F8> <Cmd>call simplefinder#PathGlob()<CR>
  call feedkeys("\<F8>*.md\<CR>", 'xt')
  call s:Wait('1 result')
  call assert_match('src/a.md', getline(4))
  call assert_match('glob (1) +\*.md', getline(3))
  call feedkeys("\<Esc>", 'xt')
  nunmap <F6>

  " A local refinement must not be silently dropped by a new transport.
  let g:simpleremote_workspace = {'kind': 'fixture', 'target': 'local', 'root': '/sample'}
  SimpleFinderResume
  call s:Wait('error')
  call assert_match('Local globs active', getline(4))
  call feedkeys("\<Esc>", 'xt')
  unlet g:simpleremote_workspace
  SimpleFinderResume
  call s:Wait('1 result')
  call assert_match('src/a.md', getline(4))
  call feedkeys("\<Esc>", 'xt')

  " While a panel is open, no marks or rows from a previous workspace
  " can ever be resolved against the newly selected project root.
  SimpleFinderFiles
  call s:Wait('4 results')
  call s:Glob('*.rs', '3 results')
  call feedkeys("\<Tab>", 'xt')
  call assert_match('1 marked', getline(1))
  let s:panel = win_getid()
  let s:list = getqflist({'id': 0, 'changedtick': 0})
  let g:simpleremote_workspace = {'id': 7, 'kind': 'fixture', 'target': 'local', 'root': '/sample'}
  doautocmd <nomodeline> User SimpleRemoteConnected
  call s:Wait('error')
  call assert_match('Local globs active', getline(4))
  call assert_notmatch('marked\|a\.rs', join(getline(1, '$')))
  call feedkeys("\<C-q>", 'xt')
  call assert_equal(s:list, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal(s:panel, win_getid())
  call feedkeys("\<Esc>", 'xt')

  " A formerly virtual workspace becomes a local projection while another
  " window is focused. Only the panel should gain a buffer-local mapping.
  SimpleFinderIGrep
  let s:panel = win_getid()
  call assert_false(get(maparg('<F6>', 'n', 0, 1), 'buffer', 0))
  wincmd p
  let s:owner = win_getid()
  let g:simpleremote_workspace.local_root = g:simplefinder_root
  let g:simpleremote_workspace.mode = 'local'
  doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
  call assert_equal(s:owner, win_getid())
  call assert_false(get(maparg('<F6>', 'n', 0, 1), 'buffer', 0))
  call win_gotoid(s:panel)
  call assert_true(get(maparg('<F6>', 'n', 0, 1), 'buffer', 0))
  call s:Glob('*.md', '0 results')
  call feedkeys("cart", 'xt')
  call s:Wait('1 result')
  call assert_match('src/a.md', getline(4))
  call feedkeys("\<Esc>", 'xt')
  unlet g:simpleremote_workspace

  " A late final batch for the cancelled search cannot repaint the filtered
  " panel. The fixture also records the exact options sent on the wire.
  SimpleFinderStop
  let g:simplefinder_daemon_path = g:simplefinder_root .. '/fixture'
  let $FINDER_GLOB_LOG = g:simplefinder_root .. '/requests'
  let $FINDER_GLOB_LEGACY = ''
  call writefile(['#!/usr/bin/env python3', 'import json, os, sys',
        \ 'legacy = bool(os.getenv("FINDER_GLOB_LEGACY"))',
        \ 'cancelled = None',
        \ 'def send(msg): print(json.dumps(msg), flush=True)',
        \ 'def row(i, path, done=True):',
        \ '    send(dict(type="grep_result", id=i, done=done, total=1, items=[dict(path=path)]))',
        \ 'for line in sys.stdin:',
        \ '    with open(os.environ["FINDER_GLOB_LOG"], "a") as log: log.write(line)',
        \ '    req = json.loads(line)',
        \ '    i = req.get("id", 0)',
        \ '    if req["type"] == "ping":',
        \ '        caps = dict(path_globs=True, stream=True, narrow_globs=not legacy)',
        \ '        send(dict(id=i, type="pong", protocol_version=4, capabilities=caps))',
        \ '    elif req["type"] == "cancel": cancelled = i',
        \ '    elif req["type"] == "grep":',
        \ '        if legacy: row(i, "legacy.rs")',
        \ '        elif req.get("narrow_globs"):',
        \ '            row(i, "fresh.rs")',
        \ '            row(cancelled, "stale.rs")',
        \ '        else: row(i, "old.rs", False)'], g:simplefinder_daemon_path)
  call setfperm(g:simplefinder_daemon_path, 'rwx------')
  SimpleFinderIGrep cart
  for s:i in range(200)
    if getline(4) =~# 'old.rs' | break | endif
    sleep 10m
  endfor
  call assert_match('old.rs', getline(4))
  call assert_match('searching', getline(1))
  call s:Glob('src/**', '1 result')
  call assert_match('fresh.rs', getline(4))
  let s:requests = map(readfile($FINDER_GLOB_LOG), {_, line -> json_decode(line)})
  call assert_equal(['ping', 'grep', 'cancel', 'grep'], map(copy(s:requests), {_, req -> req.type}))
  call assert_equal(s:requests[1].id, s:requests[2].id)
  call assert_false(has_key(s:requests[1], 'narrow_globs'))
  call assert_equal(['src/**'], s:requests[-1].narrow_globs)
  call assert_equal(['*.rs', '*.md'], s:requests[-1].include_globs)
  call assert_equal(['*.generated.rs'], s:requests[-1].exclude_globs)
  call feedkeys("\<Esc>", 'xt')

  " An unrecognised include would widen an old daemon's search. Refuse it
  " during the resume handshake, then let the user clear it or exclude.
  SimpleFinderStop
  let $FINDER_GLOB_LEGACY = '1'
  call writefile([], $FINDER_GLOB_LOG)
  SimpleFinderResume
  call s:Wait('error')
  call assert_match('Path glob needs :JVideBuild', getline(4))
  call assert_equal(1, len(readfile($FINDER_GLOB_LOG)))
  call s:Glob('-', '1 result')
  call s:Glob('!docs/**', '1 result')
  call assert_equal(['*.generated.rs', 'docs/**'], json_decode(readfile($FINDER_GLOB_LOG)[-1]).exclude_globs)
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
