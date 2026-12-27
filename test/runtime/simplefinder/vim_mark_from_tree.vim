" Import a tree selection into the current grep result, without changing the tree.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase lines=32 columns=165
scriptencoding utf-8
let s:runtime = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:runtime)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 68
let g:simplefinder_debounce_ms = 110
let g:simpletree_daemon_path = g:jvide_daemon_path
let g:simpletree_state_file = tempname() .. '/state.json'
let g:simpletree_persist_width = 0
let g:simpletree_responsive_width = 1
let g:simpletree_auto_follow = 0
let g:simpletree_auto_refresh = 0
let g:simpletree_use_watcher = 0
let g:simpletree_git_status = 0
let g:simpletree_git_ignore = 0
if has('win32')
  set noshellslash
endif
function! s:Path(name) abort
  return has('win32') ? substitute(a:name, '\\', '/', 'g') : a:name
endfunction
let s:base = s:Path(tempname())
let s:root = s:base .. '/tree'
" A backslash at the end of a Unix directory name must survive cleanup.
let s:dir = s:root .. (has('win32') ? '/data' : '/data\')
let s:a = s:dir .. '/a.txt'
let s:b = s:dir .. '/b.txt'
let s:c = s:dir .. '/~汉 [1] #$.txt'
let s:keep = s:root .. '/a.txt'
call mkdir(s:dir, 'p')
call writefile(['hit first', 'hit second', 'hit third'], s:a)
call writefile(['hit rest'], s:b)
call writefile(['hit specific'], s:c)
call writefile(['hit outside'], s:keep)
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

function! s:View() abort
  return [win_getid(), winsaveview(), getline(2), simpletree#ExternalMarkedPaths(),
        \ getqflist({'id': 0, 'changedtick': 0}), getreginfo('"'), getreginfo('a'), @/]
endfunction

try
  execute 'cd ' .. fnameescape(s:base)
  if has('unix')
    SimpleFinderRoot /
    call assert_equal('/', g:simplefinder_root)
  elseif s:dir =~# '^\a:'
    call simplefinder#ProjectRoot(s:dir[: 1] .. '\')
    call assert_equal(s:dir[: 1] .. '/', g:simplefinder_root)
  endif
  call simplefinder#ProjectRoot(s:dir .. '///')
  call assert_equal(s:dir, g:simplefinder_root)
  " A configured root can also bypass the command entirely.
  let g:simplefinder_root = s:dir .. (has('win32') ? '\\' : '//')
  execute 'edit ' .. fnameescape(s:a)
  let s:editor = win_getid()
  let s:live = bufnr()
  call assert_false(simplefinder#MarkFromTree())
  SimpleFinderGrepBuffers! hit
  call assert_false(simplefinder#MarkFromTree())
  call assert_false(exists('*simpletree#ExternalMarkedPaths'))
  call assert_match('SimpleTree', getline('$'))
  call feedkeys("\<Esc>", 'xt')

  runtime plugin/simpletree.vim
  execute 'SimpleTree ' .. fnameescape(s:root)
  call win_gotoid(s:editor)
  call setqflist([{'filename': s:keep, 'lnum': 1, 'text': 'protected'}])
  call setreg('a', ['preserved'], 'V')
  call setreg('"', 'unchanged')
  let @/ = 'preserved'
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('Mark files', getline('$'))
  " The directory and a different file with the same basename are not hits.
  call assert_true(simpletree#MarkPaths([s:dir, s:keep]))
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('No matching rows', getline('$'))
  call s:Marks(0)
  call assert_true(simpletree#MarkPaths([s:c, s:a]))
  call feedkeys("\<Down>\<Tab>\<Down>\<Tab>", 'xt')
  let s:view = s:View()
  call feedkeys("\<F11>", 'xt')
  call assert_equal(s:view, s:View())
  call assert_match('F11 rows+.*Shift-F11 rows-', getline('$'))
  call s:Marks(5)
  " Adding again is a no-op, not a toggle. Undo only the three new marks.
  call assert_false(simplefinder#MarkFromTree())
  call feedkeys("\<S-F9>", 'xt')
  call s:Marks(2)
  call feedkeys("\<S-F10>\<F4>\<Down>", 'xt')
  call assert_match('b.txt:1:', getline('.'))
  call feedkeys("\<S-F11>", 'xt')
  call assert_match('Review marks.*1 marked', getline(1))
  call assert_match('b.txt:1:', getline('.'))
  call assert_false(simplefinder#MarkFromTree(1))
  SimpleFinderMarkUndo
  call s:Marks(5)
  call assert_match('b.txt:1:', getline('.'))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:view, s:View())
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([[s:a, 2], [s:b, 1], [s:a, 1], [s:a, 3], [s:c, 1]],
        \ map(getqflist(), {_, r -> [s:Path(getbufinfo(r.bufnr)[0].name), r.lnum]}))

  " A different match on the same physical line remains hidden and marked.
  " Import from review always uses the parked search, not all reviewed rows.
  SimpleFinderIGrep second
  call s:Wait('1 result')
  call feedkeys("\<Tab>\<C-u>hit\<F11>", 'xt')
  call assert_match('Wait for the search', getline('$'))
  call s:Wait('1 marked.*5 results')
  call feedkeys("\<F4>", 'xt')
  let s:view = s:View()
  SimpleFinderMarkFromTree
  call assert_equal(s:view, s:View())
  call assert_match('Review marks.*5 marked', getline(1))
  SimpleFinderMarkFromTree!
  call s:Marks(1)
  SimpleFinderMarkUndo
  call s:Marks(5)
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([2, 1, 2, 3, 1], map(getqflist(), {_, r -> r.lnum}))
  call assert_equal([[[4,10]], [[0,3]], [[0,3]], [[0,3]], [[0,3]]],
        \ map(getqflist(), {_, r -> r.user_data.matches}))

  " A review is complete even when the parked search was capped.
  let g:simplefinder_max_results = 2
  SimpleFinderIGrep hit
  call s:Wait('2/5 results')
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('Incomplete results', getline('$'))
  call feedkeys("\<Tab>\<F4>\<S-F11>", 'xt')
  call assert_match('Incomplete results', getline('$'))
  call s:Marks(1)
  call feedkeys("\<Esc>\<Esc>", 'xt')
  let g:simplefinder_max_results = 200

  " A stale file invalidates the whole batch. The tree and panel stay put.
  SimpleFinderGrep hit
  call s:Wait('5 results')
  let s:view = s:View()
  call delete(s:c)
  call mkdir(s:c)
  call assert_false(simplefinder#MarkFromTree())
  call assert_equal(s:view, s:View())
  call s:Marks(0)
  call delete(s:c, 'd')
  call writefile(['hit specific'], s:c)
  if has('unix') && executable('ln')
    " The same spelling now points through a different parent.
    let s:moved = s:base .. '/moved'
    call assert_equal(0, rename(s:dir, s:moved))
    call system('ln -s ' .. shellescape(s:moved) .. ' ' .. shellescape(s:dir))
    call assert_equal(0, v:shell_error)
    call assert_false(simplefinder#MarkFromTree())
    call s:Marks(0)
    call assert_equal(0, delete(s:dir))
    call assert_equal(0, rename(s:moved, s:dir))
  endif
  call assert_true(simplefinder#MarkFromTree())
  call s:Marks(4)
  call feedkeys("\<Esc>", 'xt')

  " An identically named path in a projected workspace is still remote.
  let g:simpleremote_workspace = {'kind': 'fixture', 'target': 'local', 'root': '/sample',
        \ 'mode': 'local', 'local_root': s:dir}
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('local workspace', getline('$'))
  call s:Marks(0)
  call feedkeys("\<Esc>", 'xt')
  unlet g:simpleremote_workspace
  tabnew
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  let s:windows = winnr('$')
  call assert_false(simplefinder#MarkFromTree())
  call assert_equal(s:windows, winnr('$'))
  call s:Marks(0)
  call feedkeys("\<Esc>", 'xt')
  tabclose

  " Filter a local snapshot and act in one key burst. Marks hidden by
  " fuzzy filtering survive subtraction, including those in the same file.
  call setline(1, 'hit unsaved')
  execute 'edit ' .. fnameescape(s:c)
  let s:other = bufnr()
  enew
  call setline(1, 'hit unnamed')
  let g:simplefinder_terminal_ui = 1
  SimpleFinderGrepBuffers! hit
  call feedkeys("\<F11>", 'xt')
  call s:Marks(4)
  call assert_match('F11 按树加选.*Shift-F11 按树减选', getline('$'))
  call feedkeys("second\<S-F11>\<F4>", 'xt')
  call assert_match('标记复核.*3 marked', getline(1))
  call assert_notmatch('second', join(getline(4, 6)))
  call feedkeys("\<F11>", 'xt')
  call assert_match('second', getline(7))
  call feedkeys("\<Esc>\<C-u>\<S-F11>\<S-F9>\<F4>\<S-F10>", 'xt')
  call assert_match('标记复核.*0 marked', getline(1))
  call feedkeys("\<F11>", 'xt')
  call s:Marks(4)
  call feedkeys("\<S-F9>", 'xt')
  call s:Marks(0)
  call setbufline(s:other, 1, 'revision changed')
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('Buffer changed', getline('$'))
  call s:Marks(0)
  call feedkeys("\<Esc>\<Esc>", 'xt')
  let g:simplefinder_terminal_ui = 0

  " A rename does not change the text revision. Do not retarget its rows.
  execute 'buffer ' .. s:live
  SimpleFinderGrepBuffers! hit
  call win_execute(s:editor, 'silent file ' .. fnameescape(s:dir .. '/renamed.txt'))
  call assert_false(simplefinder#MarkFromTree())
  call assert_match('unchanged local files', getline('$'))
  call s:Marks(0)
  call feedkeys("\<Esc>", 'xt')

  " Preserve global, buffer-local and xterm shifted-key alias mappings.
  SimpleFinderLines
  call assert_equal('', maparg('<F11>', 'n'))
  call assert_equal('', maparg('<S-F11>', 'n'))
  nnoremap <F11> <Cmd>let g:own_f11 = 1<CR>
  nnoremap <buffer> <S-F11> <Cmd>let g:own_shift_f11 = 1<CR>
  SimpleFinderIGrep hit
  call s:Wait('5 results')
  call feedkeys("\<F11>\<S-F11>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own_f11', 0), get(g:, 'own_shift_f11', 0)])
  call assert_notmatch('F11', getline('$'))
  SimpleFinderMarkFromTree
  call s:Marks(4)
  nunmap <F11>
  nunmap <buffer> <S-F11>
  nnoremap <F23> <Nop>
  SimpleFinderGrep hit
  call s:Wait('5 results')
  call assert_equal('<Nop>', maparg('<F23>', 'n'))
  call assert_notmatch('SimpleFinderMark', maparg('<S-F11>', 'n'))
  call feedkeys("\<Esc>", 'xt')
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  if exists('*simpletree#Stop') | call simpletree#Stop() | endif
  execute 'cd ' .. fnameescape(s:runtime)
  call delete(s:base, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
