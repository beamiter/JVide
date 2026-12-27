" Stopping the local daemon also retires searches waiting for debounce.
set nocompatible hidden nomore noswapfile
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
let g:simplefinder_debounce_ms = 240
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

try
  execute 'cd ' .. fnameescape(g:simplefinder_root)
  call writefile(['needle', 'needleX'], 'sample.txt')
  edit sample.txt

  " No daemon exists yet. Stopping before the first request must keep it so.
  SimpleFinderIGrep
  call feedkeys('needle', 'xt')
  SimpleFinderStop
  sleep 400m
  call assert_false(simplefinder#core#IsRunning())
  call assert_equal(0, simplefinder#core#Health().starts)
  call assert_match('needle', getline(2))
  call feedkeys('X', 'xt')
  call s:Wait('1 result')
  call assert_match('needleX', getline(4))

  " A previous result must not be actionable under a different prompt.
  let s:list = getqflist({'id': 0, 'changedtick': 0})
  call feedkeys("\<BS>", 'xt')
  SimpleFinderStop
  sleep 400m
  call assert_false(simplefinder#core#IsRunning())
  call assert_equal(1, simplefinder#core#Health().starts)
  call assert_notmatch('needleX', getline(4))
  call feedkeys("\<F10>\<C-q>", 'xt')
  call assert_equal(s:list, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal('SimpleFinder', bufname())

  " Explicitly restarting after a stop permits the next edit. A restart
  " during debounce also keeps the query the user typed.
  SimpleFinderRestart
  call feedkeys('X', 'xt')
  call s:Wait('1 result')
  call feedkeys("\<BS>", 'xt')
  SimpleFinderRestart
  call s:Wait('2 results')
  call feedkeys("\<Esc>", 'xt')

  " The buffer picker filters its own snapshot without using the daemon.
  SimpleFinderGrepBuffers! needle
  call feedkeys('needleX', 'xt')
  SimpleFinderStop
  call s:Wait('1 result')
  call assert_match('needleX', getline(4))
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
