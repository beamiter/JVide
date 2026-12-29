set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:dir = tempname()
let g:simpleterminal_shell = '/bin/sh'
command SimpleTerminalLocal let g:custom = 1
tnoremap <F7> user-next
runtime plugin/simpleterminal.vim
SimpleTerminalLocal
call assert_equal(1, g:custom)
call assert_false(simpleterminal#PickLocal())

" Capture the results as Finder would when resuming an older search.
call mkdir(s:dir .. '/autoload', 'p')
call writefile(['function! simplefinder#Pick(spec) abort',
      \ '  let g:picker = deepcopy(a:spec)', 'endfunction'], s:dir .. '/autoload/simplefinder.vim')
execute 'source ' .. fnameescape(s:dir .. '/autoload/simplefinder.vim')
function! SimpleRemoteTerminalSpec(...) abort
  return {'command': ['cat'], 'name': 'remote:src', 'remote': v:true,
        \ 'workspace': {'id': 53, 'kind': 'ssh', 'target': 'fixture', 'root': '/srv/src'}}
endfunction
function! LocalBuffers() abort
  return map(simpleterminal#HiddenLocals(), {_, row -> row.bufnr})
endfunction
let g:local_returns = 0
let g:local_visits = 0
autocmd User SimpleTerminalLocalShown let g:local_visits += 1
autocmd User SimpleTerminalLocalShown throw 'broken visit observer'
autocmd User SimpleTerminalLocalHidden let g:local_returns += 1
autocmd User SimpleTerminalLocalHidden throw 'broken return observer'

try
  call assert_false(simpleterminal#PickLocal())
  let s:deep = s:dir .. '/目录/é/one/very-long-shared-parent'
  let s:one = s:deep .. '/one/src'
  let s:two = s:deep .. '/two/src'
  call mkdir(s:one, 'p')
  call mkdir(s:two, 'p')
  let s:first = simpleterminal#OpenLocal(s:one)
  call assert_true(simpleterminal#VisibleLocal())
  call assert_equal([], LocalBuffers())
  call assert_equal('user-next', maparg('<F7>', 't'))
  tnoremap <buffer> <S-F7> previous-local
  SimpleTerminalHide
  call assert_false(simpleterminal#VisibleLocal())
  SimpleTerminalAlias @first
  let s:second = simpleterminal#OpenLocal(s:two)
  call assert_equal({}, simpleterminal#LocalOutput('@first'), 'terminal popup is still open')
  SimpleTerminalHide
  let s:snapshot = simpleterminal#HiddenLocals()
  call assert_equal([s:snapshot[1]], simpleterminal#HiddenLocals(s:first))
  call assert_equal([], simpleterminal#HiddenLocals(-1))
  call assert_equal([s:second, s:first], LocalBuffers())
  call assert_equal([v:true, v:false], map(copy(s:snapshot), {_, row -> row.current}))
  call assert_equal(s:one .. '/', s:snapshot[1].cwd)
  let s:output = simpleterminal#LocalOutput('@first')
  call assert_equal([s:first, '@first', s:one .. '/'], [s:output.bufnr, s:output.alias, s:output.cwd])
  call assert_equal(s:second, simpleterminal#LocalOutput().bufnr)
  call assert_equal('', simpleterminal#LocalOutput().alias)
  let s:visit = s:snapshot[1].visit
  call assert_equal(s:first, simpleterminal#LocalOutput('', s:first, s:visit).bufnr)
  call assert_equal({}, simpleterminal#LocalOutput('', s:first))
  call assert_equal({}, simpleterminal#LocalOutput('', 0, s:visit))
  call assert_equal({}, simpleterminal#LocalOutput('', s:second, s:visit))
  call assert_equal({}, simpleterminal#LocalOutput('@first', s:first, s:visit))
  for s:bad in ['@', '@fir', '@FIRST', '@missing', 'first', string(s:first), ' @first']
    call assert_equal({}, simpleterminal#LocalOutput(s:bad), 'reject selector ' .. s:bad)
  endfor
  call assert_equal(s:snapshot, simpleterminal#HiddenLocals(), 'reading output does not visit a shell')
  let s:snapshot[1].alias = '@changed'
  call assert_equal('@first', simpleterminal#HiddenLocals()[1].alias)
  call assert_false(simpleterminal#ResumeLocal(s:first))
  call assert_false(simpleterminal#ResumeLocal(s:first, s:snapshot[0].visit))

  " Ordinary local and remote jobs are independent of the embedded list.
  SimpleTerminalNew!
  call assert_false(simpleterminal#VisibleLocal())
  SimpleTerminalHide
  SimpleTerminalAlias @plain
  let s:remote = simpleterminal#Run('')
  call assert_false(simpleterminal#VisibleLocal())
  SimpleTerminalHide
  SimpleTerminalAlias @remote
  let s:all = simpleterminal#State().sessions
  call assert_equal(4, len(s:all))
  call assert_equal(2, g:local_returns, 'only embedded shells announce a local return')
  call assert_equal(2, g:local_visits, 'only embedded shells announce a local visit')
  call assert_true(s:all[-1].remote)
  call assert_equal(0, simpleterminal#HiddenLocal())
  call assert_equal({}, simpleterminal#LocalOutput())
  call assert_equal({}, simpleterminal#LocalOutput('@plain'))
  call assert_equal({}, simpleterminal#LocalOutput('@remote'))
  call assert_equal(s:first, simpleterminal#LocalOutput('@first').bufnr)
  call assert_equal([s:second, s:first], LocalBuffers())
  for s:job in s:all[2:]
    call assert_false(simpleterminal#ResumeLocal(s:job.bufnr, s:job.visit))
  endfor
  call assert_true(simpleterminal#PickLocal())
  call assert_notmatch('报错', g:picker.hint, 'standalone picker has no diagnostics provider')
  call assert_equal({'edit': '恢复', 'preview': '详情'}, g:picker.buttons)
  let g:reads = []
  function! JVideSessionDiagnostics(buf, visit, location) abort
    let output = simpleterminal#LocalOutput('', a:buf, a:visit)
    call add(g:reads, [output.bufnr, a:location])
  endfunction
  call assert_true(simpleterminal#PickLocal('@first'))
  call assert_match('\^V 报错 \^X 位置', g:picker.hint)
  call assert_equal('导入报错', g:picker.buttons.vsplit)
  call assert_equal('位置列表', g:picker.buttons.split)
  call assert_equal('@first', g:picker.query)
  call assert_equal(v:false, g:picker.initial_preview)
  call assert_equal(2, len(g:picker.items))
  let s:row = g:picker.items[1]
  call assert_match('#' .. s:first .. '  @first  one/src$', s:row.display)
  call assert_match('#' .. s:second .. '  two/src$', g:picker.items[0].display)
  call assert_true(stridx(s:row.search, s:one .. '/') >= 0)
  call assert_equal(s:one .. '/', s:row.preview_lines[-1])
  call assert_false(has_key(s:row, 'bufnr'))
  call assert_false(has_key(s:row, 'path'))
  call assert_match('启动目录', join(s:row.preview_lines))

  " A read on an aliased or unnamed session leaves the current job alone.
  call g:picker.Accept(s:row, 'vsplit')
  call g:picker.Accept(g:picker.items[0], 'split')
  call assert_equal([[s:first, v:false], [s:second, v:true]], g:reads)
  call assert_equal(0, simpleterminal#State().popup)
  call assert_equal(3, simpleterminal#State().current)
  let g:reads = []

  " A resumed search cannot be accepted in another source or workspace.
  split
  call g:picker.Accept(s:row, 'split')
  call g:picker.Accept(s:row, 'edit')
  close
  let g:simpleremote_workspace = {'id': 53}
  call assert_equal({}, simpleterminal#LocalOutput('@first'))
  call g:picker.Accept(s:row, 'vsplit')
  call g:picker.Accept(s:row, 'edit')
  unlet g:simpleremote_workspace
  call assert_equal(0, simpleterminal#State().popup)
  call assert_equal(3, simpleterminal#State().current)
  call g:picker.Accept(s:row, 'edit')
  call assert_equal(s:first, winbufnr(simpleterminal#State().popup))
  call assert_equal('previous-local', maparg('<S-F7>', 't'))
  call assert_match('#' .. s:first, popup_getoptions(simpleterminal#State().popup).title)
  SimpleTerminalHide
  call assert_equal([s:first, s:second], LocalBuffers())
  call assert_equal({}, simpleterminal#LocalOutput('', s:first, s:visit), 'stale snapshot')
  call g:picker.Accept(s:row, 'split')
  call g:picker.Accept(s:row, 'edit')
  call assert_equal(0, simpleterminal#State().popup, 'visited since this search')
  call assert_true(simpleterminal#PickLocal())
  SimpleTerminalAlias @changed
  call assert_equal({}, simpleterminal#LocalOutput('@first'), 'renamed shell')
  call g:picker.Accept(g:picker.items[0], 'vsplit')
  call g:picker.Accept(g:picker.items[0], 'edit')
  call assert_equal([], g:reads, 'stale selections cannot export output')
  call assert_equal(0, simpleterminal#State().popup, 'alias changed since search')

  " A split is already showing this terminal. Do not take it over.
  execute 'sbuffer ' .. s:first
  call assert_equal([s:second], LocalBuffers())
  wincmd p
  call assert_equal({}, simpleterminal#LocalOutput('@changed'), 'visible in a split')
  wincmd p
  close
  call assert_true(simpleterminal#PickLocal())
  call job_stop(term_getjob(s:first), 'kill')
  for i in range(100)
    if job_status(term_getjob(s:first)) !=# 'run' | break | endif
    sleep 10m
  endfor
  call assert_equal({}, simpleterminal#LocalOutput('@changed'), 'exited shell')
  call g:picker.Accept(g:picker.items[0], 'edit')
  call assert_equal([s:second], LocalBuffers())
  call assert_equal(0, simpleterminal#State().popup, 'no fallback to a different job')
  call assert_equal(3, len(simpleterminal#State().sessions))
  call assert_true(simpleterminal#ResumeLocal(s:second, s:snapshot[0].visit))
  call assert_equal(s:second, winbufnr(simpleterminal#State().popup))
  SimpleTerminalHide

  " Crop the left edge of an emoji sequence across several terminal widths.
  " The joiner is displayed by Vim as <200d>, a single indivisible unit.
  let s:end = "👩🏽‍💻🇨🇳e\u0301"
  let s:mixed = s:dir .. '/' .. repeat('界', 18) .. s:end
  call mkdir(s:mixed, 'p')
  let s:id = simpleterminal#OpenLocal(s:mixed .. '/')
  for s:pct in [20, 25, 30, 36, 41, 49, 52]
    let g:simpleterminal_width = s:pct
    doautocmd VimResized
    let s:opts = popup_getoptions(simpleterminal#State().popup)
    call assert_true(strwidth(s:opts.title) <= s:opts.maxwidth, s:opts.title)
    call assert_match(' #' .. s:id .. ' …', s:opts.title)
    let s:suffix = matchstr(s:opts.title, '…\zs.*\ze  F8 隐藏')
    let s:rest = substitute(s:suffix, '^界*', '', '')
    call assert_true(index(["e\u0301", "🇨🇳e\u0301", strtrans(s:end)], s:rest) >= 0, s:opts.title)
  endfor
finally
  SimpleTerminalHide
  for s:session in simpleterminal#State().sessions
    call job_stop(term_getjob(s:session.bufnr), 'kill')
  endfor
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
