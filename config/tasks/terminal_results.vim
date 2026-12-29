vim9script

import './task_results.vim' as Results

const MAX_BYTES = 2 * 1024 * 1024
const MAX_LINES = 2000
var request = 0
final LOAD = g:vimrc_context

def Source(): bool
  return g:VimrcLocalProjectSource(false) && empty(win_gettype()) && !&diff && !&previewwindow
enddef

# Rereading a watch process should keep the selected error and leave room
# in Vim's history. Compare the live list, since users can edit it in place.
def SameResults(location: bool, spec: dict<any>): bool
  var fields = {title: 0, size: 0, context: 0}
  var current = location ? getloclist(0, fields) : getqflist(fields)
  if current.size != len(spec.items) || current.title !=# spec.title
      || type(current.context) != v:t_dict || current.context !=# spec.context
    return false
  endif
  var items = location ? getloclist(0) : getqflist()
  var paths: dict<string> = {}
  for i in range(len(items))
    var old = items[i]
    var row = spec.items[i]
    if !old.valid || !old.bufnr || old.vcol || old.end_lnum || old.end_col || !empty(old.pattern)
        || old.lnum != row.lnum || old.col != row.col || old.type !=# row.type || old.text !=# row.text
      return false
    endif
    # Vim may reuse a buffer opened through a symlink for the real file.
    if !has_key(paths, old.bufnr)
      var path = fnamemodify(bufname(old.bufnr), ':p')
      try
        paths[old.bufnr] = path ==# row.filename ? path : resolve(path)
      catch /^Vim/
        return false
      endtry
    endif
    if paths[old.bufnr] !=# row.filename
      return false
    endif
  endfor
  return true
enddef

def Publish(location: bool, root: string, cwd: string, lines: list<string>, label: string,
    session: number = 0)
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
  var context: dict<any> = {vimrc: 'terminal', root: root, cwd: cwd}
  var spec = {items: rows, title: 'JVide · ' .. label, context: context}
  if session > 0
    context.session = session
    if SameResults(location, spec)
      g:VimrcShowResults(location)
      return
    endif
  endif
  g:VimrcPublishResults(location, spec)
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

# Match the resolved launch directory, including when a shell started in
# a symlinked subdirectory. Completion and import use the same boundary.
def ShellDirectory(root: string, path: string): string
  if empty(root) || !isdirectory(path)
    return ''
  endif
  try
    var directory = resolve(path)
    if directory !=# '/'
      directory = substitute(directory, '/$', '', '')
    endif
    return directory ==# root || stridx(directory, root ==# '/' ? '/' : root .. '/') == 0 ? directory : ''
  catch /^Vim/
    # The directory may have disappeared or become a cyclic symlink.
  endtry
  return ''
enddef

def Complete(lead: string, _cmd: string, _pos: number): list<string>
  var choices: list<string> = []
  if empty(lead) || lead[0] ==# '@'
    if exists('*simpleterminal#HiddenLocals') && g:VimrcLocalTerminal() && Source()
      var root = g:VimrcProjectRoot('', true)
      for row in simpleterminal#HiddenLocals()
        if !empty(row.alias) && stridx(row.alias, lead) == 0 && !empty(ShellDirectory(root, row.cwd))
          add(choices, row.alias)
        endif
      endfor
    endif
    if !empty(lead)
      return choices
    endif
    extend(choices, ['@', '+'])
  endif
  if stridx(lead, nr2char(96)) < 0
    for path in getcompletion(lead, 'file', true)
      add(choices, fnameescape(path[0] ==# '@' || path ==# '+' ? './' .. path : path))
    endfor
  endif
  return choices
enddef

# An explicit read only. No clipboard polling or parsing in redraw hooks.
def Import(location: bool, name: string, buf: number = 0, visit: number = -1)
  request += 1
  if !Source()
    g:VimrcWarn('请从本地源码窗口导入终端报错')
    return
  endif
  var root = g:VimrcProjectRoot('', true)
  if empty(name) || name =~# '^@.'
    var output = exists('*simpleterminal#LocalOutput') && g:VimrcLocalTerminal()
      ? simpleterminal#LocalOutput(name, buf, visit) : {}
    if empty(output)
      g:VimrcWarn(empty(name) && !buf ? '请先用 Space vT s 启动内嵌终端，再按 F8 隐藏'
        : '找不到指定的隐藏本地终端，原列表未变')
      return
    endif
    var cwd = ShellDirectory(root, output.cwd)
    if empty(cwd)
      g:VimrcWarn('内嵌终端启动目录不在当前项目内，原列表未变')
      return
    endif
    var label = '终端 #' .. output.bufnr .. (empty(output.alias) ? '' : ' ' .. output.alias)
    Publish(location, root, cwd, output.lines, label, output.bufnr)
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
      # Custom completion returns fnameescape()d paths. Decode them
      # literally, without evaluating wildcards or command substitutions.
      var path = substitute(name, '\\\(.\)', '\1', 'g')
      if stridx(name, '~/') == 0
        path = expand('~') .. path[1 :]
      endif
      var size = getfsize(path)
      if getftype(path) !=# 'file' || size < 0 || size > MAX_BYTES
        g:VimrcWarn('请指定不超过 2 MiB 的本地普通日志文件')
        return
      endif
      # Binary mode keeps embedded NULs detectable. Allow a final LF
      # after the last accepted line without truncating a longer file.
      lines = readfile(path, 'b', MAX_LINES + 2)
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

def g:JVideSessionDiagnostics(buf: number, visit: number, location: bool)
  if buf > 0 && visit > 0
    Import(location, '', buf, visit)
  endif
enddef

command! -nargs=? -bang -complete=customlist,Complete JVideDiagnostics call Import('<bang>' ==# '!', <q-args>)
