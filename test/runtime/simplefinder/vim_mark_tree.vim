" Send explicit Finder marks to an existing tree without leaving the panel.
set nocompatible encoding=utf-8 hidden nomore noswapfile lines=32 columns=165
scriptencoding utf-8
let s:runtime = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:runtime)
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 62
let g:simplefinder_debounce_ms = 120
let g:simpletree_daemon_path = g:jvide_daemon_path
let g:simpletree_state_file = tempname() .. '/state.json'
let g:simpletree_persist_width = 0
let g:simpletree_responsive_width = 1
let g:simpletree_auto_follow = 0
let g:simpletree_auto_refresh = 0
let g:simpletree_use_watcher = 0
let g:simpletree_git_status = 0
let g:simpletree_git_ignore = 0
let s:base = tempname()
let s:tree = s:base .. '/tree'
let s:dir = s:tree .. '/data'
let s:a = s:dir .. '/a.txt'
let s:b = s:dir .. '/~汉 [1] #$.txt'
let s:keep = s:tree .. '/keep.txt'
let g:simplefinder_root = s:dir
call mkdir(s:dir, 'p')
call writefile(['hit', 'hit', 'shared'], s:a)
call writefile(['hit blue'], s:b)
call writefile(['keep'], s:keep)
call writefile(['shared'], s:base .. '/outside.txt')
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

function! s:View() abort
  return [win_getid(), getcurpos(), winsaveview(), getline(1, line('$') - 1),
        \ getqflist({'id': 0, 'changedtick': 0}), getreginfo('"'), getreginfo('a'), @/]
endfunction

function! s:Transfer(key, paths) abort
  let before = s:View()
  call feedkeys(a:key, 'xt')
  call assert_equal(before, s:View())
  call assert_equal(sort(copy(a:paths)), simpletree#ExternalMarkedPaths())
endfunction

try
  execute 'cd ' .. fnameescape(s:base)
  execute 'edit ' .. fnameescape(s:a)
  let s:editor = win_getid()
  call assert_false(simplefinder#MarkTree())
  " Missing or older integration must never autoload or create the tree.
  SimpleFinderGrepBuffers! hit
  call feedkeys("\<Tab>", 'xt')
  call assert_false(simplefinder#MarkTree())
  call assert_match('SimpleTree', getline('$'))
  call assert_false(exists('*simpletree#MarkPaths'))
  call feedkeys("\<Esc>", 'xt')
  runtime plugin/simpletree.vim
  execute 'SimpleTree ' .. fnameescape(s:tree)
  call simpletree#OnRevealActive(s:keep)
  for s:i in range(200)
    if simpletree#ExternalSelectedPath() ==# s:keep && !simpletree#TestGetState().loading_count
      break
    endif
    sleep 10m
  endfor
  call assert_true(simpletree#MarkPaths([s:keep]))
  call win_gotoid(s:editor)
  call setqflist([{'filename': s:keep, 'lnum': 1, 'text': 'protected'}])
  call setreg('a', ['unchanged'], 'V')
  call setreg('"', 'unchanged')
  let @/ = 'preserved'
  SimpleFinderIGrep hit
  call s:Wait('3 results')
  call s:Transfer("\<S-F5>", [s:keep])
  call assert_match('Mark rows', getline('$'))
  " One file, two rows hidden behind a later query. No action queues while
  " the query is pending. Finder and tree undo histories stay independent.
  call feedkeys("\<F9>\<C-u>blue\<F5>", 'xt')
  call assert_match('Wait for the search', getline('$'))
  call s:Wait('2 marked.*1 result')
  call assert_equal([s:keep], simpletree#ExternalMarkedPaths())
  call s:Transfer("\<F5>", [s:a, s:keep])
  call assert_match('F5 tree+.*Shift-F5 replace', getline('$'))
  call feedkeys("\<Tab>\<F4>\<Down>", 'xt')
  call assert_match('Review marks.*3 marked', getline(1))
  call s:Transfer("\<S-F5>", [s:a, s:b])
  SimpleTreeMarkUndo
  call assert_equal(sort([s:a, s:keep]), simpletree#ExternalMarkedPaths())
  call feedkeys("\<S-F9>", 'xt')
  call assert_match('Review marks.*2 marked', getline(1))
  SimpleFinderMarkTree!
  call assert_equal([s:a], simpletree#ExternalMarkedPaths())
  call feedkeys("\<S-F10>", 'xt')
  call assert_match('Review marks.*3 marked', getline(1))
  call s:Transfer("\<F5>", [s:a, s:b])
  " A marked file replaced by a directory cannot become a directory mark.
  call assert_true(simpletree#MarkPaths([s:keep]))
  call delete(s:b)
  call mkdir(s:b)
  call s:Transfer("\<S-F5>", [s:a, s:b, s:keep])
  call assert_match('named', getline('$'))
  call delete(s:b, 'd')
  call writefile(['hit blue'], s:b)
  call s:Transfer("\<S-F5>", [s:a, s:b])
  call feedkeys("\<F10>", 'xt')
  call s:Transfer("\<S-F5>", [s:a, s:b])
  call feedkeys("\<Esc>\<Esc>", 'xt')

  " One out-of-root path invalidates the entire replacement.
  let g:simplefinder_root = s:base
  SimpleFinderGrep shared
  call s:Wait('2 results')
  call feedkeys("\<F10>", 'xt')
  call s:Transfer("\<S-F5>", [s:a, s:b])
  call assert_match('SimpleTree', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_root = s:dir

  " Read absolute names at search time. Unsaved text is fine, but
  " disappearing or renamed buffers must not redirect a saved mark.
  call setline(1, 'unsaved live')
  SimpleFinderGrepBuffers! live
  call feedkeys("\<F10>", 'xt')
  call s:Transfer("\<S-F5>", [s:a])
  call assert_true(simpletree#MarkPaths([s:keep]))
  call win_execute(s:editor, 'silent file ' .. fnameescape(s:b))
  call s:Transfer("\<S-F5>", [s:a, s:keep])
  call assert_match('unchanged local files', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  call setline(2, 'live more')
  let s:live = bufnr()
  enew
  call setline(1, 'live unnamed')
  SimpleFinderGrepBuffers! live
  call feedkeys("\<F10>more\<F4>", 'xt')
  call s:Transfer("\<S-F5>", [s:a, s:keep])
  call assert_match('named', getline('$'))
  call setbufline(s:live, 1, 'changed')
  call s:Transfer("\<F5>", [s:a, s:keep])
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<Esc>\<Esc>", 'xt')

  " Even a local projection of a remote workspace is not a local search.
  let g:simpleremote_workspace = {'kind': 'fixture', 'target': 'local', 'root': '/sample',
        \ 'mode': 'local', 'local_root': s:dir}
  SimpleFinderIGrep hit
  call s:Wait('3 results')
  call feedkeys("\<F10>", 'xt')
  call s:Transfer("\<S-F5>", [s:a, s:keep])
  call assert_match('local workspace', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  unlet g:simpleremote_workspace

  " A different tab has no tree. Do not borrow another tab's window.
  tabnew
  SimpleFinderIGrep hit
  call s:Wait('3 results')
  call feedkeys("\<F10>", 'xt')
  let s:windows = winnr('$')
  call assert_false(simplefinder#MarkTree(1))
  call assert_equal(s:windows, winnr('$'))
  call assert_equal(sort([s:a, s:keep]), simpletree#ExternalMarkedPaths())
  call feedkeys("\<Esc>", 'xt')
  tabclose

  SimpleFinderLines
  call assert_equal('', maparg('<F5>', 'n'))
  call assert_equal('', maparg('<S-F5>', 'n'))
  nnoremap <F5> <Cmd>let g:own_f5 = 1<CR>
  nnoremap <buffer> <S-F5> <Cmd>let g:own_shift_f5 = 1<CR>
  SimpleFinderGrep hit
  call s:Wait('3 results')
  call feedkeys("\<F10>\<F5>\<S-F5>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own_f5', 0), get(g:, 'own_shift_f5', 0)])
  call assert_notmatch('F5', getline('$'))
  SimpleFinderMarkTree
  call assert_equal(sort([s:a, s:b, s:keep]), simpletree#ExternalMarkedPaths())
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
