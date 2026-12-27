" Exchange marked grep files with the open tree filter, independent of tree marks.
set nocompatible encoding=utf-8 hidden nomore noswapfile lines=32 columns=210
scriptencoding utf-8
let s:runtime = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:runtime)
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 53
let g:simplefinder_debounce_ms = 120
let g:simpletree_daemon_path = g:jvide_daemon_path
let g:simpletree_state_file = tempname() .. '/state.json'
let g:simpletree_persist_width = 0
let g:simpletree_width = 21
let g:simpletree_responsive_width = 0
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
let g:simplefinder_root = s:dir .. '//'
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

function! s:Context() abort
  return [win_getid(), getcurpos(), winsaveview(), getline(2), winwidth(0),
        \ simpletree#ExternalMarkedPaths(), simpletree#MarkRevision(),
        \ getqflist({'id': 0, 'changedtick': 0}), getreginfo('"'), getreginfo('a'), @/]
endfunction

function! s:Filter(paths) abort
  call assert_equal(sort(copy(a:paths)), simpletree#ExternalFilteredPaths())
endfunction

let s:c = s:dir .. '/c.txt'
call writefile(['hit green'], s:c)
call writefile(['shared'], s:dir .. '/.hidden')
try
  execute 'cd ' .. fnameescape(s:base)
  execute 'edit ' .. fnameescape(s:a)
  let s:editor = win_getid()
  let s:live = bufnr()
  call assert_false(simplefinder#FilterTree())
  call assert_false(simplefinder#MarkFromFilter())
  SimpleFinderGrepBuffers! hit
  call feedkeys("\<Tab>\<F2>", 'xt')
  call assert_match('SimpleTree', getline('$'))
  call assert_false(simplefinder#MarkFromFilter())
  call assert_false(exists('*simpletree#ExternalFilteredPaths'))
  call feedkeys("\<Esc>", 'xt')

  runtime plugin/simpletree.vim
  execute 'SimpleTree ' .. fnameescape(s:tree)
  call win_gotoid(s:editor)
  call setqflist([{'filename': s:keep, 'lnum': 1, 'text': 'protected'}])
  call setreg('a', ['unchanged'], 'V')
  call setreg('"', 'unchanged')
  let @/ = 'preserved'
  SimpleFinderIGrep blue
  call s:Wait('1 result')
  call assert_false(simplefinder#FilterTree())
  call assert_match('Mark rows', getline('$'))
  call assert_false(simplefinder#MarkFromFilter())
  call assert_match('Apply a path filter', getline('$'))

  " An explicit directory must not pull in the other files below it.
  call assert_true(simpletree#MarkPaths([s:dir, s:c, s:keep]))
  SimpleTreeFilterMarked
  call s:Filter([s:dir, s:c, s:keep])
  call assert_true(simpletree#MarkPaths([s:keep], 'replace'))
  call assert_false(simplefinder#MarkFromFilter())
  call assert_match('No matching rows', getline('$'))
  call feedkeys("\<Tab>\<C-u>hit\<F2>\<F12>", 'xt')
  call assert_match('Wait for the search', getline('$'))
  call s:Wait('1 marked.*4 results')
  call s:Filter([s:dir, s:c, s:keep])
  call feedkeys("\<F9>\<F4>\<Down>", 'xt')
  call assert_match('Review marks.*3 marked', getline(1))
  call assert_match('a.txt:1:', getline('.'))

  " A hidden snapshot from 'blue' and two visible rows in one file.
  let s:context = s:Context()
  let s:review = getline(1, line('$') - 1)
  call feedkeys("\<F2>", 'xt')
  call s:Filter([s:a, s:b])
  call assert_match('F2 filter.*F12 filter+.*Shift-F12 filter-', getline('$'))
  let s:revision = simpletree#FilterRevision()
  call assert_true(simplefinder#FilterTree())
  call assert_equal(s:revision, simpletree#FilterRevision())
  call assert_equal(s:context, s:Context())
  call assert_equal(s:review, getline(1, line('$') - 1))
  SimpleTreeFilterBack
  call s:Filter([s:dir, s:c, s:keep])
  call feedkeys("\<F12>", 'xt')
  call assert_equal(s:context, s:Context())
  call assert_match('4 marked', getline(1))
  call assert_match('c.txt:1:', getline(7))
  call assert_false(simplefinder#MarkFromFilter())
  call feedkeys("\<S-F12>", 'xt')
  call assert_match('3 marked', getline(1))
  call assert_false(simplefinder#MarkFromFilter(1))
  call feedkeys("\<S-F9>", 'xt')
  call assert_match('4 marked', getline(1))
  SimpleTreeFilterForward
  call s:Filter([s:a, s:b])
  call feedkeys(":SimpleFinderMarkFromFilter\<CR>", 'xt')
  call assert_match('5 marked', getline(1))
  call feedkeys(":SimpleFinderMarkFromFilter!\<CR>", 'xt')
  call assert_match('2 marked', getline(1))
  call assert_match('c.txt:1:', getline('.'))
  call feedkeys("\<S-F9>", 'xt')
  call assert_equal(s:context, s:Context())
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal([[s:b, 1, 5], [s:a, 1, 1], [s:a, 2, 1], [s:c, 1, 1], [s:b, 1, 1]],
        \ map(getqflist(), {_, r -> [getbufinfo(r.bufnr)[0].name, r.lnum, r.col]}))

  " A stale filter member blocks every import. Capped search results
  " remain incomplete even though the review itself is complete.
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call delete(s:b)
  call assert_false(simplefinder#MarkFromFilter())
  call assert_match('Refresh the SimpleTree', getline('$'))
  call writefile(['hit blue'], s:b)
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_max_results = 2
  SimpleFinderGrep hit
  call s:Wait('2/4 results')
  call feedkeys("\<Tab>\<F4>\<S-F12>", 'xt')
  call assert_match('Incomplete results', getline('$'))
  call assert_match('1 marked', getline(1))
  call feedkeys("\<Esc>\<Esc>", 'xt')
  let g:simplefinder_max_results = 200

  " Never silently filter a subset of hidden or out-of-root files.
  let s:revision = simpletree#FilterRevision()
  let g:simplefinder_hidden = 1
  SimpleFinderGrep shared
  call s:Wait('2 results')
  call feedkeys("\<F10>\<F2>", 'xt')
  call assert_match('hidden paths', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_hidden = 0
  let g:simplefinder_root = s:base
  SimpleFinderGrep shared
  call s:Wait('2 results')
  call feedkeys("\<F10>", 'xt')
  call assert_false(simplefinder#FilterTree())
  call assert_equal(s:revision, simpletree#FilterRevision())
  call s:Filter([s:a, s:b])
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_root = s:dir

  " Local buffer imports validate changedtick, including unmarking.
  execute 'buffer ' .. s:live
  call setline(1, 'live hit')
  SimpleFinderGrepBuffers! live
  call assert_true(simplefinder#MarkFromFilter())
  call setbufline(s:live, 1, 'changed')
  call assert_false(simplefinder#MarkFromFilter(1))
  call assert_false(simplefinder#FilterTree())
  call assert_match('Buffer changed', getline('$'))
  call assert_match('1 marked', getline(1))
  call feedkeys("\<Esc>", 'xt')

  " Another tab and a remote projection are never local handoffs.
  tabnew
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call feedkeys("\<Tab>", 'xt')
  call assert_false(simplefinder#FilterTree())
  call assert_false(simplefinder#MarkFromFilter())
  call assert_match('SimpleTree in this tab', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  tabclose
  let g:simpleremote_workspace = {'kind': 'fixture', 'target': 'local', 'root': '/sample',
        \ 'mode': 'local', 'local_root': s:dir}
  SimpleFinderIGrep hit
  call s:Wait('4 results')
  call feedkeys("\<Tab>", 'xt')
  call assert_false(simplefinder#FilterTree())
  call assert_false(simplefinder#MarkFromFilter())
  call assert_match('local workspace', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  unlet g:simpleremote_workspace

  SimpleFinderLines
  for s:key in ['<F2>', '<F12>', '<S-F12>']
    call assert_equal('', maparg(s:key, 'n'))
  endfor
  nnoremap <F2> <Cmd>let g:own2 = 1<CR>
  nnoremap <buffer> <F12> <Cmd>let g:own12 = 1<CR>
  nnoremap <F24> <Nop>
  SimpleFinderGrep hit
  call s:Wait('4 results')
  call feedkeys("\<Tab>\<F2>\<F12>", 'xt')
  call assert_equal([1, 1], [get(g:, 'own2', 0), get(g:, 'own12', 0)])
  call assert_notmatch('SimpleFinderMark', maparg('<S-F12>', 'n'))
  call assert_notmatch('F2 filter\|F12 filter', getline('$'))
  SimpleFinderFilterTree
  call s:Filter([s:a])
  call assert_equal([s:keep], simpletree#ExternalMarkedPaths())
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
