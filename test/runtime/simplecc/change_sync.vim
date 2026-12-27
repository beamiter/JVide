" Document sync belongs to a buffer, not to whichever buffer is current.
"
" One global debounce timer whose callback read the *current* buffer meant that
" typing in a.rs and jumping to b.rs inside g:simplecc_change_delay (120ms --
" well within a gd jump or CTRL-^) sent b.rs a didChange it had not earned,
" burning a version on it, and never flushed a.rs at all. The server kept
" answering completions, hover and diagnostics from a.rs's pre-edit text until
" it was edited again, saved, or completion was triggered inside it.
"
" Run:  vim -Nu NONE -n -i NONE -es -S test/change_sync.vim

set nocompatible
set encoding=utf-8
set nomore
set noswapfile
" Buffers must survive being switched away from: with 'nohidden' the buffer
" left behind is unloaded, and a modified one cannot be left at all.
set hidden

let s:root = fnamemodify(expand('<sfile>'), ':p:h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
call delete(s:root .. '/tests/change-sync-errors.log')

let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
runtime plugin/simplecc.vim
execute 'source ' .. fnameescape(s:root .. '/autoload/simplecc.vim')

let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid

function! s:Call(name, ...) abort
  return call(function(printf('<SNR>%d_%s', s:sid, a:name)), a:000)
endfunction

function! s:Wait(expr, ms) abort
  let l:i = 0
  while l:i < a:ms / 10
    if eval(a:expr)
      return 1
    endif
    sleep 10m
    let l:i += 1
  endwhile
  return eval(a:expr)
endfunction

let s:trace = tempname()
let s:daemon = tempname()
call writefile([
      \ '#!/usr/bin/env bash',
      \ 'set -euo pipefail',
      \ 'while IFS= read -r line; do',
      \ '  case "$line" in',
      \ '    *''"type":"initialize"''*)',
      \ '      id="$(printf ''%s\n'' "$line" | sed -n ''s/.*"id":\([0-9][0-9]*\).*/\1/p'')"',
      \ '      printf ''{"type":"initialized","id":%s,"capabilities":{"project_trust":1}}\n'' "$id"',
      \ '      ;;',
      \ '    *''"type":"shutdown"''*)',
      \ '      id="$(printf ''%s\n'' "$line" | sed -n ''s/.*"id":\([0-9][0-9]*\).*/\1/p'')"',
      \ '      printf ''{"type":"shutdown","id":%s}\n'' "$id"',
      \ '      exit 0',
      \ '      ;;',
      \ '    *)',
      \ '      printf ''%s\n'' "$line" >> ' .. shellescape(s:trace),
      \ '      ;;',
      \ '  esac',
      \ 'done',
      \ ], s:daemon)
call assert_equal(1, setfperm(s:daemon, 'rwx------'))
let g:simplecc_daemon_path = s:daemon

" Every didChange seen so far, oldest first.
function! s:Changes() abort
  let l:out = []
  for l:line in readfile(s:trace)
    let l:msg = json_decode(l:line)
    if get(l:msg, 'type', '') ==# 'textDocument/didChange'
      call add(l:out, l:msg)
    endif
  endfor
  return l:out
endfunction

" A didChange is full-text on the first versions of a document and incremental
" afterwards; both carry the edited text, in different shapes.
function! s:ChangeText(msg) abort
  if has_key(a:msg, 'text')
    return a:msg.text
  endif
  return join(map(copy(get(a:msg, 'changes', [])), {_, c -> get(c, 'text', '')}), "")
endfunction

function! s:ChangeFor(uri) abort
  for l:msg in reverse(s:Changes())
    if get(l:msg, 'uri', '') ==# a:uri
      return l:msg
    endif
  endfor
  return {}
endfunction

call writefile([], s:trace)
call simplecc#Start()
call assert_equal(1, s:Wait("g:simplecc_status ==# 'ready'", 2000))

let g:simplecc_change_delay = 30

let s:a = tempname() .. '.rs'
let s:b = tempname() .. '.rs'
call writefile(['fn a() {}'], s:a)
call writefile(['fn b() {}'], s:b)

execute 'edit! ' .. fnameescape(s:b)
setfiletype rust
execute 'edit! ' .. fnameescape(s:a)
setfiletype rust
call s:Wait('0', 100)

let s:uri_a = simplecc#PathToUri(s:a)
let s:uri_b = simplecc#PathToUri(s:b)
let s:bufa = s:Call('BufnrForPath', s:a)
let s:bufb = s:Call('BufnrForPath', s:b)

" ----------------------------------------------- the timer owns its buffer ---

" Edit a.rs, schedule its flush, then leave for b.rs without letting the
" autocommands help: this is the debounce firing after the user moved on.
call setline(1, 'fn a() { let edited = 1; }')
call s:Call('ScheduleDidChange', s:bufa)
execute 'noautocmd buffer ' .. s:bufb
call writefile([], s:trace)
call assert_equal(1, s:Wait('!empty(s:Changes())', 2000),
      \ 'the scheduled flush must happen even though the user moved on')

let s:msg = s:Changes()[0]
call assert_equal(s:uri_a, get(s:msg, 'uri', ''),
      \ 'the flush belongs to the buffer that scheduled it, not the current one')
call assert_equal(1, s:ChangeText(s:msg) =~# 'let edited',
      \ 'and it carries that buffer''s text: ' .. string(s:ChangeText(s:msg)))
call assert_equal({}, s:ChangeFor(s:uri_b),
      \ 'the buffer that was merely switched to must not get a didChange')

" ------------------------------------------------- leaving flushes, per buffer ---

execute 'noautocmd buffer ' .. s:bufa
call writefile([], s:trace)
call setline(1, 'fn a() { let again = 2; }')
call simplecc#OnTextChanged()
" BufLeave fires here: the edits must go out while a.rs is still current.
execute 'buffer ' .. s:bufb
call s:Wait('!empty(s:Changes())', 2000)
call assert_notequal({}, s:ChangeFor(s:uri_a),
      \ 'leaving a buffer inside the debounce window must flush it')
call assert_equal(1, s:ChangeText(s:ChangeFor(s:uri_a)) =~# 'let again',
      \ 'with the edits that were pending when it was left')

" Both buffers keep their own timer: editing b.rs cannot cancel a.rs's flush.
call writefile([], s:trace)
execute 'noautocmd buffer ' .. s:bufa
call setline(1, 'fn a() { let third = 3; }')
call s:Call('ScheduleDidChange', s:bufa)
execute 'noautocmd buffer ' .. s:bufb
call setline(1, 'fn b() { let other = 4; }')
call s:Call('ScheduleDidChange', s:bufb)
call assert_equal(1, s:Wait('len(s:Changes()) >= 2', 2000),
      \ 'two edited buffers produce two flushes: ')
call assert_equal(1, s:ChangeText(s:ChangeFor(s:uri_a)) =~# 'let third',
      \ 'a.rs keeps its own timer')
call assert_equal(1, s:ChangeText(s:ChangeFor(s:uri_b)) =~# 'let other',
      \ 'and editing b.rs does not cancel it')

" After version 2 the mode depends on the running providers, including
" starts and restarts between edits. Exercise the actual listener and wire.
execute 'noautocmd buffer ' .. s:bufa
function! s:Provider(name, caps, primary) abort
  call s:Call('OnServerStatus', {'server': a:name, 'status': 'running',
        \ 'filetypes': ['rust'], 'primary_filetypes': a:primary ? ['rust'] : [],
        \ 'capabilities': a:caps})
endfunction

function! s:Sync() abort
  call writefile([], s:trace)
  call s:Call('SendDidChange', s:bufa)
  call assert_equal(1, s:Wait('!empty(s:Changes())', 2000))
  return s:ChangeFor(s:uri_a)
endfunction

call s:Provider('other', {'incremental_sync': v:true}, 0)
call setline(1, ['let waiting = 1;', 'tail'])
call assert_equal("let waiting = 1;\ntail\n", get(s:Sync(), 'text', ''))
for s:caps in [{}, {'incremental_sync': v:false}]
  call s:Provider('primary', s:caps, 1)
  call setline(1, 'let value = "中文🌐";')
  call assert_equal("let value = \"中文🌐\";\ntail\n", get(s:Sync(), 'text', ''))
endfor
call s:Provider('primary', {'incremental_sync': v:true}, 1)
call s:Provider('other', {'incremental_sync': v:false}, 0)
call setline(1, 'updated')
call assert_equal("updated\ntail\n", get(s:Sync(), 'text', ''))

call s:Provider('other', {'incremental_sync': v:true}, 0)
for s:i in range(100)
  call setline(1, 'let n = ' .. s:i .. ';')
  call listener_flush(s:bufa)
endfor
call append(1, 'inserted')
call listener_flush(s:bufa)
call setline(2, 'replaced')
let s:edits = get(s:Sync(), 'changes', [])
call assert_equal(["let n = 99;\n", "inserted\n", "replaced\n"],
      \ map(copy(s:edits), {_, edit -> edit.text}))
call assert_equal([[0, 1], [1, 1], [1, 2]],
      \ map(copy(s:edits), {_, edit -> [edit.range.start.line, edit.range.end.line]}))

" A second synchronous flush at this tick must not burn a version. The
" following real edit acts as the ordering barrier for the fake daemon.
let s:version = s:ChangeFor(s:uri_a).version
call s:Call('SendDidChange', s:bufa)
call setline(2, 'last')
call assert_equal(s:version + 1, s:Sync().version)

" Reopening a document after a server restart snapshots edits which the
" existing listener has yet to deliver. Never replay that insertion.
call append(0, 'already in snapshot')
call s:Call('SendDidOpen', s:bufa)
call s:Call('SendDidChange', s:bufa)
call setline(3, 'next')
let s:changes = get(s:Sync(), 'changes', [])
call assert_equal(["next\n"], map(copy(s:changes), {_, edit -> edit.text}))

" Replay a batch as the server would. Vim can group several changes into
" one callback or flush them separately, depending on its version.
function! s:CheckBatch(before) abort
  let l:rows = copy(a:before)
  for l:edit in s:Sync().changes
    let l:first = l:edit.range.start.line
    let l:end = l:edit.range.end.line
    call assert_inrange(l:first, len(l:rows), l:end)
    if l:end > l:first
      call remove(l:rows, l:first, l:end - 1)
    endif
    call extend(l:rows, split(l:edit.text, "\n", 1)[:-2], l:first)
  endfor
  call assert_equal(getline(1, '$'), l:rows)
endfunction

let s:before = getline(1, '$')
call deletebufline(s:bufa, 1)
call setline(line('$'), '末行🌐')
call s:CheckBatch(s:before)
let s:before = getline(1, '$')
call append(0, 'head')
call setline(line('$'), 'tail')
call s:CheckBatch(s:before)
let s:before = getline(1, '$')
call deletebufline(s:bufa, 1, '$')
call s:CheckBatch(s:before)

call simplecc#Stop()
call s:Wait("g:simplecc_status ==# ''", 2000)
call delete(s:daemon)
call delete(s:trace)
call delete(s:a)
call delete(s:b)

if len(v:errors)
  call writefile(v:errors, s:root .. '/tests/change-sync-errors.log')
  for s:e in v:errors
    echomsg s:e
  endfor
  cquit
endif
qall!
