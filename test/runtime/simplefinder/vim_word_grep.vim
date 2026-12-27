" Exercise the negotiated daemon feature and a local fixture for SimpleRemote.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:root)
let g:simplefinder_preview = 0
let g:simplefinder_root = tempname()
call mkdir(g:simplefinder_root)
runtime plugin/simplefinder.vim

function! s:WaitFor(pattern) abort
  for i in range(300)
    if getline(1) !~# 'searching' && getline(1) =~# a:pattern
      return
    endif
    sleep 10m
  endfor
  throw 'expected ' .. a:pattern .. ', got ' .. string(getline(1, 6))
endfunction

function! SimpleRemoteShellCommand(script) abort
  let g:remote_script = a:script
  return ['/bin/sh', '-c', (g:no_rg ? 'PATH=/nonexistent; ' : '') .. a:script]
endfunction

try
  execute 'lcd ' .. fnameescape(g:simplefinder_root)
  call writefile(['carton cart CART cart_name', '购物cart', 'cart2', 'cart!'], 'data.txt')
  edit data.txt
  SimpleFinderIGrep cart
  call s:WaitFor('4 results')
  call assert_notmatch('\[word\]', getline(2))
  call feedkeys("\<C-]>", 'xt')
  call s:WaitFor('2 results')
  call assert_match('\[word\]', getline(2))
  call assert_equal(2, len(filter(prop_list(4), {_, p -> p.type ==# 'sf_match'})))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:WaitFor('2 results')
  call feedkeys("\<C-q>", 'xt')
  cclose
  let s:rows = getqflist()
  call assert_equal([1, 4], map(copy(s:rows), {_, row -> row.lnum}))
  call assert_equal([[7, 11], [12, 16]], s:rows[0].user_data.matches)
  SimpleFinderBuffers
  call assert_false(get(maparg('<C-]>', 'n', 0, 1), 'buffer', 0))
  call feedkeys("\<Esc>", 'xt')

  let g:simplefinder_word_regexp = 1
  let g:simplefinder_regex = 1
  SimpleFinderGrep ca.t
  call s:WaitFor('2 results')
  call feedkeys("\<C-]>", 'xt')
  call s:WaitFor('4 results')
  call feedkeys("\<Esc>", 'xt')

  let g:simpleremote_workspace = {'kind': 'fixture', 'target': 'local', 'root': '/demo'}
  let g:no_rg = 1
  SimpleFinderIGrep cart
  call s:WaitFor('error')
  call assert_match('Whole word needs remote rg', getline(4))
  call feedkeys("\<Esc>", 'xt')
  if executable('rg')
    let g:no_rg = 0
    SimpleFinderIGrep cart
    call s:WaitFor('2 results')
    call assert_match('--word-regexp', g:remote_script)
    call feedkeys("\<Esc>", 'xt')
  endif

  " A legacy daemon can silently ignore unknown options. Never send a
  " whole-word request to it, but allow turning the option back off.
  unlet g:simpleremote_workspace
  SimpleFinderStop
  let g:simplefinder_daemon_path = g:simplefinder_root .. '/legacy'
  call writefile(['#!/usr/bin/env python3', 'import json, sys', 'for line in sys.stdin:',
        \ '    req = json.loads(line)',
        \ '    reply = dict(id=req["id"], type="pong", protocol_version=4, capabilities={})',
        \ '    if req["type"] == "grep": reply.update(type="grep_result", items=[])',
        \ '    print(json.dumps(reply), flush=True)'], g:simplefinder_daemon_path)
  call setfperm(g:simplefinder_daemon_path, 'rwx------')
  SimpleFinderIGrep cart
  call s:WaitFor('error')
  call assert_match('Whole word needs :JVideBuild', getline(4))
  call feedkeys("\<C-]>", 'xt')
  call s:WaitFor('0 results')
  call feedkeys("\<Esc>", 'xt')

  " Closing before pong discards the panel request. Resume still shares
  " the daemon's original negotiation deadline, even if it never replies.
  SimpleFinderStop
  let g:simplefinder_daemon_path = g:simplefinder_root .. '/silent'
  call writefile(['#!/bin/sh', 'while IFS= read -r line; do :; done'], g:simplefinder_daemon_path)
  call setfperm(g:simplefinder_daemon_path, 'rwx------')
  SimpleFinderIGrep cart
  call assert_match('searching', getline(1))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:WaitFor('error')
  call assert_match('\[word\]', getline(2))
  call assert_match('Whole word needs :JVideBuild', getline(4))
  call feedkeys("\<Esc>", 'xt')
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  execute 'lcd ' .. fnameescape(s:root)
  call delete(g:simplefinder_root, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
