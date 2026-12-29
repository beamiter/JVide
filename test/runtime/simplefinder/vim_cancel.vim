" An explicit cancellation belongs only to the current picker invocation.
set nocompatible encoding=utf-8 nomore noswapfile hidden columns=80 lines=25
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simplefinder.vim
file picker-owner.txt
let g:events = []
let s:owner = win_getid()
let s:spec = {'items': [{'display': 'one'}], 'Cancel': {-> add(g:events, ['cancel', win_getid()])},
      \ 'Accept': {_, mode -> add(g:events, [mode, win_getid()])}}
try
  call simplefinder#Pick(s:spec)
  call feedkeys("\<Esc>", 'xt')
  call assert_equal([['cancel', s:owner]], g:events)
  SimpleFinderResume
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(1, len(g:events))
  call simplefinder#Pick(s:spec)
  call feedkeys("\<CR>", 'xt')
  call assert_equal(['edit', s:owner], g:events[-1])
  call simplefinder#Pick(s:spec)
  call simplefinder#Pick({'items': [{'display': 'unrelated'}]})
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(2, len(g:events))
  call simplefinder#Pick(s:spec)
  call win_execute(s:owner, 'enew')
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(2, len(g:events), 'a different source cannot resume a shell')
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
