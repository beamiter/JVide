vim9script

import './terminal_view.vim' as View
import '../tasks/task_results.vim' as Results

# Read one result by index. A timer may replace the list, reopen the panel
# or rename its destination while the preview is open.
def Target(menu: dict<any>, idx: number): dict<any>
  var list = menu.list
  var fields = {id: 0, idx: idx, changedtick: 0, items: 0}
  var info = menu.local ? getloclist(menu.win, fields) : getqflist(fields)
  if winbufnr(menu.win) != menu.buf || line('.', menu.win) != menu.line
      || get(info, 'id', 0) != list.id || info.changedtick != list.tick
    g:VimrcWarn('诊断列表已变化，请重新预览')
    return {}
  endif
  var row = get(info.items, 0, {})
  var buf = get(row, 'bufnr', 0)
  var path = buf > 0 ? get(getbufinfo(buf), 0, {name: ''}).name : ''
  if empty(path) || !row.valid || !empty(getbufvar(buf, '&buftype'))
      || empty(list.root) || Results.File(list.root, path) !=# list.paths[idx - 1]
    g:VimrcWarn('诊断对应的文件已移动或失效')
    return {}
  endif
  return {path: path, buf: buf, lnum: row.lnum, col: max([1, row.col])}
enddef

# Keep the original source intact. A split made from a two-line quickfix
# window would only be two lines tall, so split its editor instead.
def OpenSplit(menu: dict<any>, idx: number, split: string): bool
  var owner = empty(win_gettype()) ? menu.win : View.Editor(menu.local)
  if owner <= 0 || !empty(win_gettype(owner)) || !empty(getwinvar(owner, '&buftype'))
      || getwinvar(owner, '&previewwindow') || !win_gotoid(owner) || win_getid() != owner
      || !g:VimrcLocalProjectSource(false)
    g:VimrcWarn('请从源码窗口切到诊断列表后再分屏')
    return false
  endif
  var target = View.SplitTarget(split, menu.win, function(Target, [menu, idx]))
  if empty(target)
    return false
  endif
  execute 'hide buffer ' .. target.buf
  return bufnr() == target.buf
enddef

def Accept(menu: dict<any>, idx: number, split: string = '', Place: func = null_function)
  if win_getid() != menu.win || empty(Target(menu, idx))
    return
  endif
  try
    if empty(split)
      execute (menu.local ? 'silent ll ' : 'silent cc ') .. idx
    elseif !OpenSplit(menu, idx, split)
      return
    endif
    if Place != null_function
      Place()
    else
      normal! zvzz
    endif
  catch /^Vim/
    g:VimrcWarn(v:exception)
  endtry
enddef

def Preview(menu: dict<any>, idx: number, previous: number = 0): number
  var target = Target(menu, idx)
  if empty(target)
    return 0
  endif
  var size = len(menu.list.paths)
  var browse: dict<any> = size > 1 ? {
    at: idx, count: size, previous: previous, key: string(idx),
    Move: function(Browse, [menu, idx]),
  } : {}
  browse.expected = menu.list.paths[idx - 1]
  browse.diagnostic = true
  browse.Target = function(Target, [menu, idx])
  return g:VimrcShowTextPreview(target.path, target.lnum, target.col,
    function(Accept, [menu, idx]), '终端诊断', browse)
enddef

def Browse(menu: dict<any>, idx: number, preview: number, delta: number)
  var size = len(menu.list.paths)
  if win_getid() == menu.win && Preview(menu, (idx - 1 + delta + size) % size + 1, preview) > 0
    popup_close(preview)
  endif
enddef

def g:JVideVisitDiagnostic(local: bool, at: number, preview: bool)
  var list = View.Current(local)
  if empty(list) || at < 1 || at > len(list.paths) || !g:VimrcLocalTerminal()
      || (&buftype ==# 'quickfix' ? win_gettype() !=# (local ? 'loclist' : 'quickfix')
        : !g:VimrcCanResumeTerminal())
    g:VimrcWarn('请在终端诊断列表中选择一行')
    return
  endif
  var menu = {list: list, local: local, win: win_getid(), buf: bufnr(), line: line('.')}
  if preview
    Preview(menu, at)
  else
    Accept(menu, at)
  endif
enddef

def Start()
  if &buftype !=# 'quickfix'
    g:VimrcWarn('请在终端诊断列表中选择一行')
    return
  endif
  g:JVideVisitDiagnostic(win_gettype() ==# 'loclist', line('.'), true)
enddef

command! JVideDiagnosticPreview call Start()

const SHELL_KEYS = ['<Cmd>JVideDiagnosticsShell<CR>', '<Cmd>JVideDiagnosticsShell!<CR>']

# Vim can reuse one quickfix buffer across several history entries.
# Only remove our own binding and respect both global and local mappings.
def Configure(install: bool = true)
  var local = win_gettype() ==# 'loclist'
  var list = View.Current(local)
  var binding = maparg('P', 'n', false, true)
  if !empty(list) && !empty(list.paths)
    if install && empty(binding)
      nnoremap <silent> <buffer> P <Cmd>JVideDiagnosticPreview<CR>
    endif
  elseif get(binding, 'buffer', 0) && binding.rhs ==# '<Cmd>JVideDiagnosticPreview<CR>'
    nunmap <buffer> P
  endif

  var available = !empty(get(list, 'shell', {})) && exists('*g:JVideCanResumeDiagnostics')
    && g:JVideCanResumeDiagnostics(local)
  var shell = maparg('s', 'n', false, true)
  if available
    if install && empty(shell)
      if local
        nnoremap <silent> <buffer> s <Cmd>JVideDiagnosticsShell!<CR>
      else
        nnoremap <silent> <buffer> s <Cmd>JVideDiagnosticsShell<CR>
      endif
    endif
  elseif get(shell, 'buffer', 0) && index(SHELL_KEYS, shell.rhs) >= 0
    nunmap <buffer> s
  endif
enddef

def Recheck()
  if maparg('P', 'n') ==# '<Cmd>JVideDiagnosticPreview<CR>' || index(SHELL_KEYS, maparg('s', 'n')) >= 0
    Configure(false)
  endif
enddef

var leaving = 0
augroup jvide_terminal_preview
  autocmd!
  autocmd WinLeave * leaving = exists('w:jvide_location_history') ? win_getid() : 0
  autocmd WinNew * if leaving > 0 | call View.Inherit(leaving) | endif
  autocmd FileType qf call Configure()
  autocmd BufEnter * if &buftype ==# 'quickfix' | call Configure() | endif
  autocmd User SimpleTerminalLocalHidden if &buftype ==# 'quickfix' | call Configure() | endif
  # setqflist(..., 'r') can change the tick after FileType was delivered.
  autocmd SafeState * if &buftype ==# 'quickfix' | call Recheck() | endif
augroup END
