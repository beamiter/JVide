vim9script

import './task_results.vim' as Results
import '../search/terminal_view.vim' as TerminalView

const MAX_BYTES = 2 * 1024 * 1024
const MAX_LINES = 2000
var request = 0
final LOAD = g:vimrc_context

def Source(): bool
  return g:VimrcLocalProjectSource(false) && empty(win_gettype()) && !&diff && !&previewwindow
enddef

# A shell can be relabelled and its visit serial changes on every reopen.
# The Vim channel ID belongs to the original job for its entire lifetime.
def Channel(buf: number): number
  var job = term_getjob(buf)
  return job == null_job ? -1 : get(ch_info(job), 'id', -1)
enddef

def ListInfo(location: bool, fields: dict<any>): dict<any>
  return location ? getloclist(0, fields) : getqflist(fields)
enddef

def ShellContext(location: bool, tracked: bool = false): dict<any>
  var expected = tracked ? get(TerminalView.Current(location), 'shell', {}) : TerminalView.RefreshShell(location)
  if empty(expected)
    return {}
  endif
  var ctx = TerminalView.Shell(get(ListInfo(location, {context: 0}), 'context', {}))
  return expected ==# ctx ? ctx : {}
enddef

# The workbench only inspects metadata. Recheck the root and resolve the
# launch directory on explicit refresh, before accepting the new results.
def HiddenShell(ctx: dict<any>): dict<any>
  if exists('*simpleterminal#HiddenLocals') && exists('*simpleterminal#LocalOutput')
    var shell = get(simpleterminal#HiddenLocals(ctx.session), 0, {})
    if !empty(shell) && shell.bufnr == ctx.session && Channel(shell.bufnr) == ctx.channel
      return shell
    endif
  endif
  return {}
enddef

def HiddenVisit(ctx: dict<any>): number
  return get(HiddenShell(ctx), 'visit', -1)
enddef

# With the workbench disabled no project is cached. Keep the UI available
# and defer filesystem checks until the user invokes the action.
def MayMatchProject(root: string, win: number = 0): bool
  var cached = g:VimrcCachedRoot(win)
  return !empty(root) && (empty(cached) || cached ==# root)
enddef

def g:JVideCanRefreshDiagnostics(location: bool): bool
  if !g:VimrcCanResumeTerminal()
    return false
  endif
  var ctx = ShellContext(location)
  return !empty(ctx) && MayMatchProject(ctx.root) && HiddenVisit(ctx) > 0
enddef

# A quickfix panel has no permanent owner. Require the editor from which
# the user entered it, never an arbitrary window elsewhere in the tab.
def ShellOwner(location: bool): number
  if empty(win_gettype())
    return g:VimrcCanResumeTerminal() ? win_getid() : 0
  endif
  if win_gettype() !=# (location ? 'loclist' : 'quickfix') || &buftype !=# 'quickfix'
      || !g:VimrcLocalTerminal() || !g:VimrcProjectBuffer(bufnr())
      || !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || get(g:, 'simpleremote_status', '') =~# '^connecting '
    return 0
  endif
  var owner = TerminalView.Editor(location)
  if owner <= 0 || !empty(win_gettype(owner)) || !empty(getwinvar(owner, '&buftype'))
      || getwinvar(owner, '&diff') || getwinvar(owner, '&previewwindow')
      || !g:VimrcProjectBuffer(winbufnr(owner)) || bufname(winbufnr(owner)) =~# '^\a[[:alnum:]+.-]*://'
    return 0
  endif
  return owner
enddef

def OriginalShell(location: bool, opening: bool = false): dict<any>
  var ctx = ShellContext(location, true)
  if empty(ctx) || !exists('*simpleterminal#ResumeLocal')
    return {}
  endif
  var owner = ShellOwner(location)
  if !owner
    return {}
  endif
  if !opening
    return MayMatchProject(ctx.root, owner) ? HiddenShell(ctx) : {}
  endif
  # Read the actual project on demand. Do not switch windows to open the
  # popup: F8 should return to the same panel, on the same row.
  var root = owner == win_getid() ? string(g:VimrcProjectRoot('', true))
    : trim(win_execute(owner, 'echo g:VimrcCanResumeTerminal() ? string(g:VimrcProjectRoot("", v:true)) : ""'))
  var shell = HiddenShell(ctx)
  if root !=# string(ctx.root) || empty(shell) || ShellDirectory(ctx.root, shell.cwd) !=# ctx.cwd
    return {}
  endif
  if !location && owner != win_getid()
    w:jvide_quickfix_editor = owner
  endif
  return shell
enddef

def g:JVideCanResumeDiagnostics(location: bool, expected: number = 0): bool
  # Only ResumeLocal(panel) supplies an expected buffer. Check its owner
  # on disk here even if the caller bypassed the user command.
  var shell = OriginalShell(location, expected > 0)
  return !empty(shell) && (!expected || shell.bufnr == expected)
enddef

# Leave the next Space shortcut intact on narrow terminals. Vim's actual
# message width accounts for both 'ruler' and 'showcmd'.
def ActionWarning(message: string, brief: string)
  if !g:VimrcLocalTerminal() || strdisplaywidth('[JVide] ' .. message) <= v:echospace
    g:VimrcWarn(message)
  else
    echohl WarningMsg
    echomsg strcharpart(brief, 0, max([0, v:echospace / 2]))
    echohl None
  endif
enddef

def ResumeShell(location: bool)
  var panel = &buftype ==# 'quickfix'
  var shell = OriginalShell(location, !panel)
  if empty(shell) || !simpleterminal#ResumeLocal(shell.bufnr, shell.visit, panel)
    ActionWarning('无法恢复原内嵌终端，请检查诊断来源、当前项目和会话状态', '原终端不可用')
  endif
enddef

# Vim may reuse a buffer opened through a symlink for the real file.
def ItemPath(buf: number, expected: string = ''): string
  var path = get(get(getbufinfo(buf), 0, {}), 'name', '')
  try
    return empty(path) || path ==# expected ? path : resolve(path)
  catch /^Vim/
    # A stale link cannot identify the previous selection.
  endtry
  return ''
enddef

# A successful build and an incomplete read can both have zero locations.
# Only an explicit action may dismiss the last imported results. Check the
# recorded list ID and tick, not just a provider's mutable context.
def Clearable(location: bool, cached: bool): dict<any>
  var record = TerminalView.Current(location)
  if empty(record) || empty(record.paths) || !g:VimrcLocalTerminal() || !Source()
    return {}
  endif
  var ctx = get(ListInfo(location, {context: 0}), 'context', {})
  if !TerminalView.Applies(ctx) || type(get(ctx, 'root', 0)) != v:t_string || ctx.root !=# record.root
      || TerminalView.Shell(ctx) !=# get(record, 'shell', {})
    return {}
  endif
  if cached
    return MayMatchProject(record.root) ? record : {}
  endif
  var root = g:VimrcProjectRoot('', true)
  return !empty(root) && root ==# record.root ? record : {}
enddef

def g:JVideCanClearDiagnostics(location: bool): bool
  return !empty(Clearable(location, true))
enddef

# A closed list can be brought back without another import. Redraw reads
# metadata only. Recheck the actual project and list identity on release.
def g:JVideHiddenDiagnostics(location: bool, cached: bool = true): list<number>
  var list = Clearable(location, cached)
  if empty(list) || get(ListInfo(location, {winid: 0}), 'winid', 0) != 0
    return []
  endif
  return [list.id, list.tick, len(list.paths)]
enddef

def g:JVideReopenDiagnostics(location: bool, target: list<number>)
  if !empty(target) && target == g:JVideHiddenDiagnostics(location, false)
    g:VimrcShowResults(location)
  endif
enddef

def Clear(location: bool)
  var record = Clearable(location, false)
  if empty(record)
    ActionWarning('请从同一项目的源码窗口清除导入的终端诊断', '无可清除项')
    return
  endif
  request += 1
  # Append at the end, even after :colder. Preserve newer history and the
  # original shell identity, without copying any messages or log contents.
  var context: dict<any> = {vimrc: 'terminal', root: record.root}
  extend(context, get(record, 'shell', {}))
  var spec = {nr: '$', title: 'JVide · 终端诊断已清除', items: [], context: context}
  if (location ? setloclist(0, [], ' ', spec) : setqflist([], ' ', spec)) != 0
    ActionWarning('无法清除终端诊断', '清除失败')
    return
  endif
  TerminalView.Track(location, 0, spec)
  if ListInfo(location, {winid: 0}).winid > 0
    execute location ? 'lclose' : 'cclose'
  endif
  g:VimrcResultsChanged()
  # Vim may reserve part of the command line for the ruler and showcmd.
  # Don't require a second keypress just to dismiss a confirmation.
  var message = location ? '窗口诊断已清除，:LLHistory 查看历史' : '终端诊断已清除，:QFHistory 查看历史'
  if strdisplaywidth('[JVide] ' .. message) <= v:echospace
    g:VimrcInfo(message)
  elseif v:echospace >= 6
    echo '已清除'
  endif
enddef

command! -bang JVideDiagnosticsClear call Clear('<bang>' ==# '!')

# Rereading a watch process should keep the selected error and leave room
# in Vim's history. Compare the live list, since users can edit it in place.
def SameResults(location: bool, spec: dict<any>, refresh: bool): bool
  var current = ListInfo(location, {title: 0, size: 0, context: 0})
  if current.size != len(spec.items) || (!refresh && current.title !=# spec.title)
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
    if !has_key(paths, old.bufnr)
      paths[old.bufnr] = ItemPath(old.bufnr, row.filename)
    endif
    if paths[old.bufnr] !=# row.filename
      return false
    endif
  endfor
  return true
enddef

# Follow a moved diagnostic in the same file. Resolve repeated messages by
# distance, and choose the nearest location if the old message disappeared.
def Selection(location: bool, rows: list<dict<any>>): number
  var idx = ListInfo(location, {idx: 0}).idx
  if idx <= 0
    return 1
  endif
  var old = get(ListInfo(location, {idx: idx, items: 0}).items, 0, {})
  if !get(old, 'valid', 0) || !old.bufnr
    return 1
  endif
  var path = ItemPath(old.bufnr)
  var best = 0
  var matched = false
  var line_gap = 0
  var col_gap = 0
  for i in range(len(rows))
    var row = rows[i]
    if row.filename !=# path
      continue
    endif
    var same = row.text ==# old.text
    var lines = abs(row.lnum - old.lnum)
    var cols = abs(row.col - old.col)
    if !best || (same && !matched)
        || (same == matched && (lines < line_gap || (lines == line_gap && cols < col_gap)))
      best = i + 1
      matched = same
      line_gap = lines
      col_gap = cols
    endif
  endfor
  return max([1, best])
enddef

def Publish(location: bool, root: string, cwd: string, lines: list<string>, label: string,
    session: number = 0, refresh: bool = false)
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
    ActionWarning('没有可用的项目文件位置，原列表未变', '无有效位置')
    return
  endif
  var context: dict<any> = {vimrc: 'terminal', root: root, cwd: cwd}
  var spec = {items: rows, title: 'JVide · ' .. label, context: context}
  if session > 0
    context.session = session
    context.channel = Channel(session)
    if SameResults(location, spec, refresh)
      # Even an external index-only edit changes the list tick. Reuse the
      # verified paths for previews and title markers without writing a list.
      if g:VimrcLocalTerminal() && empty(TerminalView.Current(location))
        TerminalView.Track(location, 0, spec)
      endif
      g:VimrcShowResults(location)
      return
    endif
    if refresh
      spec.idx = Selection(location, rows)
    endif
  endif
  g:VimrcPublishResults(location, spec)
enddef

def PublishShell(location: bool, root: string, output: dict<any>, expected_cwd: string = '')
  var cwd = ShellDirectory(root, output.cwd)
  if empty(cwd)
    g:VimrcWarn('内嵌终端启动目录不在当前项目内，原列表未变')
    return
  elseif !empty(expected_cwd) && cwd !=# expected_cwd
    g:VimrcWarn('原内嵌终端启动目录已变化，原列表未变')
    return
  endif
  var label = '终端 #' .. output.bufnr .. (empty(output.alias) ? '' : ' ' .. output.alias)
  Publish(location, root, cwd, output.lines, label, output.bufnr, !empty(expected_cwd))
enddef

def Refresh(location: bool)
  request += 1
  if !g:VimrcCanResumeTerminal()
    ActionWarning('请从本地直连终端的源码窗口刷新诊断', '请切回源码')
    return
  endif
  var ctx = ShellContext(location)
  if empty(ctx)
    ActionWarning((location ? '当前位置列表' : '当前 quickfix') .. '并非来自内嵌终端或来源已变化，原列表未变',
      '无原终端')
    return
  endif
  var root = g:VimrcProjectRoot('', true)
  if root !=# ctx.root
    ActionWarning('当前项目与原终端诊断不符，原列表未变', '项目不符')
    return
  endif
  var visit = HiddenVisit(ctx)
  var output = visit > 0 ? simpleterminal#LocalOutput('', ctx.session, visit) : {}
  if empty(output)
    ActionWarning('原内嵌终端已退出、未隐藏或启动目录不可用，原列表未变', '原终端不可用')
    return
  endif
  PublishShell(location, root, output, ctx.cwd)
enddef

# An external clipboard reader may finish after another search, a window
# change, or a reload. Don't publish into an unrelated editing context.
def Origin(location: bool): list<any>
  var fields = {id: 0, changedtick: 0, idx: 0}
  return [request, win_getid(), bufnr(), expand('%:p'), b:changedtick, ListInfo(location, fields)]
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

# A details editor lives in the Finder window. Resolve the project from
# its original source again, even when only the root markers have changed.
def g:JVideSessionInProject(path: string, cwd: string): bool
  try
    return !empty(ShellDirectory(g:VimrcProjectRoot(path, true), cwd))
  catch /^Vim/
    # The original source directory may no longer resolve.
  endtry
  return false
enddef

# Called in the source window before the embedded shell opens. Import()
# checks the actual session and project again after the popup closes.
def g:JVideCanImportSession(cwd: string): bool
  return g:VimrcLocalTerminal() && Source() && g:JVideSessionInProject('', cwd)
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
    PublishShell(location, root, output)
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
command! -bang JVideDiagnosticsRefresh call Refresh('<bang>' ==# '!')
command! -bang JVideDiagnosticsShell call ResumeShell('<bang>' ==# '!')
