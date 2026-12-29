vim9script

import './task_results.vim' as Results

const MAX_BYTES = 2 * 1024 * 1024
const MAX_LINES = 2000
var request = 0
final LOAD = g:vimrc_context

def Source(): bool
  return g:VimrcLocalProjectSource(false) && empty(win_gettype()) && !&diff && !&previewwindow
enddef

def Publish(location: bool, root: string, cwd: string, lines: list<string>, label: string)
  if len(lines) > MAX_LINES
    g:VimrcWarn('一次最多导入 2000 行日志，原列表未变')
    return
  endif
  var budget = MAX_BYTES
  for line in lines
    budget -= strlen(line)
    if budget < 0
      g:VimrcWarn('一次最多导入 2 MiB 日志，原列表未变')
      return
    endif
  endfor
  var rows = Results.Diagnostics(root, cwd, lines)
  if empty(rows)
    g:VimrcWarn('没有可用的项目文件位置，原列表未变')
    return
  endif
  var context = {vimrc: 'terminal', root: root, cwd: cwd}
  g:VimrcPublishResults(location, {items: rows, title: 'JVide · ' .. label, context: context})
enddef

# An external clipboard reader may finish after another search, a window
# change, or a reload. Don't publish into an unrelated editing context.
def Origin(location: bool): list<any>
  var fields = {id: 0, changedtick: 0, idx: 0}
  return [request, win_getid(), bufnr(), expand('%:p'), b:changedtick,
    location ? getloclist(0, fields) : getqflist(fields)]
enddef

def Clipboard(location: bool, root: string, origin: list<any>, ok: bool, text: string)
  if LOAD isnot g:vimrc_context || origin !=# Origin(location) || mode() !=# 'n' || !Source()
      || !g:VimrcLocalTerminal() || root !=# g:VimrcProjectRoot('', true)
      || (has('popupwin') && !empty(popup_list()))
    return
  endif
  if !ok
    g:VimrcWarn('无法读取系统剪贴板，请用 :JVideDiagnostics 导入日志文件')
  elseif strlen(text) > MAX_BYTES || count(text, "\n") > MAX_LINES
    g:VimrcWarn('剪贴板日志超过 2000 行或 2 MiB，原列表未变')
  else
    var lines = split(text, "\n", true)
    if !empty(lines) && lines[-1] ==# ''
      remove(lines, -1)
    endif
    Publish(location, root, root, lines, '剪贴板')
  endif
enddef

# An explicit read only. No clipboard polling or parsing in redraw hooks.
def Import(location: bool, name: string)
  request += 1
  if !Source()
    g:VimrcWarn('请从本地源码窗口导入终端报错')
    return
  endif
  var root = g:VimrcProjectRoot('', true)
  if empty(name)
    var output = exists('*simpleterminal#LocalOutput') ? simpleterminal#LocalOutput() : {}
    if empty(output)
      g:VimrcWarn('请先用 Space vT s 启动内嵌终端，再按 F8 隐藏')
      return
    endif
    # Resolve relative paths from the shell launch directory. Keep the
    # project root as the boundary, so ../ paths inside it still work.
    var directory = resolve(output.cwd)
    if directory !=# root && stridx(directory, root ==# '/' ? '/' : root .. '/') != 0
      g:VimrcWarn('当前内嵌终端属于其他项目')
      return
    endif
    var cwd = directory ==# '/' ? '/' : substitute(directory, '/$', '', '')
    Publish(location, root, cwd, output.lines, '终端 #' .. output.bufnr)
  elseif name ==# '@'
    Publish(location, root, root, getreg('"', 1, true), '寄存器')
  elseif name ==# '+'
    if !g:VimrcLocalTerminal() || (exists(':SimpleCopyPaste') != 2 && !exists('*simpleclipboard#PasteText'))
      g:VimrcWarn('读取剪贴板需要本地直连终端和 SimpleClipboard')
      return
    endif
    simpleclipboard#PasteText(function(Clipboard, [location, root, Origin(location)]))
  else
    var lines: list<string> = []
    try
      var size = getfsize(name)
      if getftype(name) !=# 'file' || size < 0 || size > MAX_BYTES
        g:VimrcWarn('请指定不超过 2 MiB 的本地普通日志文件')
        return
      endif
      # Binary mode keeps embedded NULs detectable. Allow a final LF
      # after the last accepted line without truncating a longer file.
      lines = readfile(name, 'b', MAX_LINES + 2)
      if !empty(lines) && lines[-1] ==# ''
        remove(lines, -1)
      endif
    catch /^Vim/
      g:VimrcWarn('无法读取日志文件')
      return
    endtry
    Publish(location, root, root, lines, '日志')
  endif
enddef

command! -nargs=? -bang -complete=file JVideDiagnostics call Import('<bang>' ==# '!', <q-args>)
