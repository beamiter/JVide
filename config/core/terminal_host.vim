vim9script

import './terminal_location.vim' as Location
import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

# Unlike Vim's built-in xterm, the hosted jterm entry lacks the focus
# termcodes. Vim already decodes CSI I/O and pairs these on :! and exit.
if !v:vim_did_enter && g:VimrcLocalTerminal() && &term ==# 'jterm-256color'
    && $JTERM_JVIDE_TUI ==# 'title-v1' && get(g:, 'jvide_terminal_focus', true)
    && has('mouse_sgr') && &esckeys && empty(&t_fe) && empty(&t_fd)
    && (&t_ti .. &t_te .. &t_TI .. &t_TE) !~# '1004'
    && len(split(execute('verbose set t_fe?'), "\n")) == 1
    && len(split(execute('verbose set t_fd?'), "\n")) == 1
  &t_fe = "\e[?1004h"
  &t_fd = "\e[?1004l"
endif

const HOSTS = ['anvil', 'forge', 'ember', 'frost', 'aether']

# Used on redraw. Defer directory and executable discovery until opening.
def g:VimrcCanPickTerminal(): bool
  return has('popupwin') && g:VimrcLocalTerminal() && g:VimrcLocalProjectSource(false)
enddef

def g:VimrcCanResumeTerminal(): bool
  return !&diff && !&previewwindow && empty(win_gettype()) && g:VimrcCanPickTerminal()
enddef

def g:VimrcHasLocalSessions(): bool
  return g:VimrcCanResumeTerminal() && exists('*simpleterminal#HiddenLocals')
    && (exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick'))
    && !empty(simpleterminal#HiddenLocals())
enddef

def g:VimrcCanCopyLocation(): bool
  return g:VimrcLocalTerminal() && g:VimrcLocalProjectSource() && (!exists('+key') || empty(&key))
    && Location.Readable(expand('%:p'))
enddef

# A new file need not exist yet. Only its directory must be on disk.
def g:VimrcCanCopyDirectory(): bool
  return g:VimrcLocalTerminal() && g:VimrcLocalProjectSource(false) && (!exists('+key') || empty(&key))
    && (empty(bufname()) || !empty(Location.PublicTarget(expand('%:p'))))
enddef

def Copied(label: string, outcome: string, disk: bool = false)
  var message = label .. '命令已复制到寄存器'
  if outcome ==# 'success'
    message = label .. '命令已复制到剪贴板'
  elseif index(['pending', 'queued'], outcome) >= 0
    message ..= '，剪贴板写入中'
  endif
  if &columns >= 64
    g:VimrcInfo(message .. (disk ? '，仅打开磁盘版本' : ''))
  else
    # Keep the picker usable without Vim's hit-enter prompt.
    echo disk ? '已复制 · 磁盘版' : '已复制' .. trim(label)
  endif
enddef

def CopyLocation()
  if !g:VimrcCanCopyLocation()
    g:VimrcWarn('只可复制非敏感的本地磁盘文件位置')
    return
  endif
  Copied('定位', Location.Copy(expand('%:p'), line('.'), col('.'), true), &modified)
enddef

def CompleteHost(prefix: string, _line: string, _pos: number): list<string>
  return filter(copy(HOSTS), (_, name) => stridx(name, tolower(prefix)) == 0)
enddef

def Exited(_job: job, status: number)
  if status != 0 && !v:dying
    g:VimrcWarn(printf('宿主窗口已退出，退出码 %d。请用 jvide --doctor 检查宿主路径', status))
  endif
enddef

def Destination(directory: bool): string
  if !g:VimrcLocalProjectSource(false) || !empty($SSH_CONNECTION)
      || !empty($SSH_CLIENT) || !empty($SSH_TTY)
    g:VimrcWarn('请从本地编辑窗口打开项目终端')
    return ''
  endif
  return directory ? (empty(bufname()) ? getcwd() : expand('%:p:h')) : g:VimrcProjectRoot('', true)
enddef

def CheckedDirectory(directory: bool, expected: string): string
  var path = Destination(directory)
  if empty(path)
    return ''
  elseif !empty(expected) && path !=# expected
    g:VimrcWarn('目标目录已变化，请重新选择终端')
    return ''
  endif
  if !isdirectory(path) || path =~# '[[:cntrl:]]'
    g:VimrcWarn('当前目录不存在或名称含控制字符')
    return ''
  endif
  return path
enddef

# Only copy on an explicit request. Never feed a running shell.
def CopyDirectory(directory: bool, expected: string = '')
  if !g:VimrcCanCopyDirectory()
    g:VimrcWarn('只可复制非敏感的本地终端目录')
    return
  endif
  var path = CheckedDirectory(directory, expected)
  if empty(path)
    return
  elseif path[0] !=# '/' || empty(Location.PublicTarget(path))
    g:VimrcWarn('只可复制非敏感的本地终端目录')
    return
  endif
  Copied('cd ', Location.CopyDirectory(path))
enddef

# Only the dedicated read-only action passes a file. A plain shell
# continues to receive just its initial directory.
def Launch(name: string, directory: bool, expected: string = '', embedded: bool = false,
    view: bool = false)
  var path = CheckedDirectory(directory, expected)
  if empty(path)
    return
  endif
  if embedded
    simpleterminal#OpenLocal(path)
    return
  endif
  var host = tolower(empty(name) ? g:VimrcTerminalHost() : name)
  if index(HOSTS, host) < 0
    g:VimrcWarn('请指定宿主 ' .. join(HOSTS, ' / '))
    return
  endif
  Start(host, path, view ? {path: expand('%:p'), lnum: line('.'), column: col('.'), modified: &modified} : {})
enddef

# A preview can belong to a tree, a log or an unloaded file. Never use
# the editor under the popup as its path, working directory or position.
def Start(host: string, path: string, point: dict<any>)
  var cli = g:jvide_root .. '/utils/jvide'
  if !has('job') || !executable(cli) || !executable('python3')
    g:VimrcWarn('打开宿主需要 Vim +job、Python 3 和 JVide 启动器')
    return
  endif
  try
    var args = [cli, '--host', host]
    var options: dict<any> = {
      in_io: 'null', out_io: 'null', err_io: 'null', stoponexit: '', exit_cb: Exited,
    }
    if !empty(point)
      options.cwd = path
      extend(args, ['--view', '--at', printf('%d:%d', point.lnum, point.column), '--', point.path])
    else
      extend(args, ['--terminal', '--', path])
    endif
    var child = job_start(args, options)
    if job_status(child) ==# 'fail'
      g:VimrcWarn('无法启动 ' .. host)
    elseif !empty(point)
      var notice = host .. (!empty(point.modified) ? ' · 只读磁盘版' : ' · 只读')
      if &columns >= 48
        g:VimrcInfo('正在打开 ' .. notice)
      else
        echo notice
      endif
    endif
  catch
    g:VimrcWarn('无法启动 ' .. host)
  endtry
enddef

# Same precedence as utils/jvide. The picker only inspects executable
# files, leaving actual resolution and the clean child env to the launcher.
def Origin(host: string): string
  if executable(g:jvide_root .. '/target/terminals/' .. host .. '/current/' .. host)
    return '本地构建'
  endif
  return executable(host) ? 'PATH' : ''
enddef

const ROW_COLORS = [['Title', '[1-5]'], ['MoreMsg', '.*\zs当前'],
    ['Comment', '.*\zs\%(PATH\|本地\%(构建\)\?\|未找到\|缺失\)\ze\%($\|  \[\)'],
    ['Special', '.*\zs\[\%(新窗查看\|查看磁盘\|查看\)\]$']]
const GUIDE = ['↑↓ j/k 移动', '1–5    选中宿主', 'Tab    项目根目录 / 文件目录',
  'Enter  新开终端窗口', '双击   新开终端窗口', 'a f e  按首字母循环选中',
  'r      刷新宿主路径', '点目录 切换目标目录', '滚轮   移动', 'Esc    取消', 'F1     返回']

def Folder(menu: dict<any>, budget: number, compact: bool = false): string
  var name = menu.directory ? '文件目录' : '项目根目录'
  if strwidth(name) > budget || (compact && strwidth(name) + 5 > budget)
    name = menu.directory ? '文件' : '项目'
  endif
  var room = min([20, budget - strwidth(name) - 1])
  if compact && room >= 2 && room < 5
    var tail = Card.Display(fnamemodify(menu.path, ':t'))
    name ..= ' ' .. Card.Clip(empty(tail) ? '/' : tail, room, true)
  elseif room >= 4
    var path = Card.Display(fnamemodify(menu.path, ':~'))
    var shown = Card.Clip(path, room, true)
    var slash = stridx(shown, '/')
    name ..= ' ' .. (shown !=# path && slash >= 0 ? '…' .. strpart(shown, slash) : shown)
  endif
  return name
enddef

# A single toolbar keeps the active host and the directory unchanged.
# Its right edge stays fixed as the directory changes. Only complete
# controls receive a hit range, never a caption found in the path.
def ButtonHeading(menu: dict<any>)
  var primary = [['[新窗]', 'Enter']]
  if menu.embedded
    insert(primary, ['[内嵌]', 's'])
  endif
  if menu.sessions
    add(primary, ['[会话]', 'h'])
  endif
  var extra: list<list<string>> = []
  if menu.location
    add(extra, ['[复制定位]', 'y'])
  endif
  if menu.copy_dir
    add(extra, ['[复制 cd]', 'd'])
  endif
  var width = menu.width
  # At 40 columns both copy commands still fit alongside these icons.
  var icons = width < 41 && menu.location && menu.copy_dir
  add(extra, [icons ? '[↻]' : '[刷新]', 'r'])
  add(extra, [icons ? '[?]' : '[帮助]', 'F1'])
  var close = [width < 45 ? '[×]' : '[关闭]', 'Esc']
  var choices = primary + extra + [close]
  # Preserve room for the folder, including its two brackets.
  if menu.more
    choices = extra + [['[返回]', 'back'], close]
  elseif strwidth(join(mapnew(choices, (_, pair) => pair[0]), ' ')) + 21 > width
    choices = primary + [[width < 40 ? '[…]' : '[更多]', 'more'], close]
  endif
  # On a split terminal remove gutters before dropping a button. The
  # secondary toolbar always retains a way back and a way out.
  var reserve = menu.more ? 0 : 7
  var cells = 0
  for pair in choices
    cells += strwidth(pair[0])
  endfor
  while len(choices) > 2 && cells + reserve > width
    cells -= strwidth(remove(choices, -3)[0])
  endwhile
  if cells + reserve > width
    cells -= strwidth(remove(choices, 0)[0])
  endif
  var space = width - cells
  var gap = space >= len(choices) - 1 + (menu.more ? 0 : 12) ? ' ' : ''
  var left = space - (len(choices) - 1) * strlen(gap)
  menu.buttons = {}
  menu.field = {}
  var title = ''
  if left >= 7
    title = '[' .. Folder(menu, left - (left < 12 ? 2 : 3), true) .. ']'
    menu.buttons.directory = [1, strwidth(title) + 1]
  endif
  title = View.Pad(title, left)
  for [label, action] in choices
    var start = strwidth(title) + 1
    if start + strwidth(label) - 1 <= width
      menu.buttons[action] = [start, start + strwidth(label)]
      title ..= label .. gap
    endif
  endfor
  menu.toolbar = trim(title, ' ', 2)
enddef

def Heading(menu: dict<any>)
  if has_key(menu, 'preview')
    var preview = menu.preview
    var at = printf(':%d:%d', preview.lnum, preview.column)
    var controls = menu.width >= 42 ? [['r', '[刷新]'], ['Esc', '[返回]']] : [['Esc', '[返回]']]
    var label = empty(preview.modified) ? '只读' : '磁盘版'
    var width = menu.width
    menu.buttons = {}
    menu.field = {}
    var suffix = ''
    for [action, text] in reverse(controls)
      var start = width - strwidth(text)
      menu.buttons[action] = [start + 1, width + 1]
      suffix = ' ' .. text .. suffix
      width = start - 1
    endfor
    var room = width - strwidth(at .. label) - 2
    var name = Card.Clip(preview.name, max([0, room]), true)
    var caption = room > 0 ? label .. ' ' .. name .. at : label
    menu.toolbar = View.Pad(caption, width) .. suffix
    return
  endif
  if g:VimrcLocalTerminal() && &ttymouse ==# 'sgr' && &mouse =~# '[an]'
      && get(g:, 'jvide_terminal_mouse', true)
    ButtonHeading(menu)
    return
  endif
  if has_key(menu, 'toolbar')
    remove(menu, 'toolbar')
  endif
  menu.more = false
  var actions = 'Tab 切换  Enter 新窗' .. (menu.embedded ? '  s 内嵌' : '')
  var compact = menu.embedded ? 'Tab  Enter  s 内嵌' : 'Tab  Enter'
  var extra = (menu.sessions ? '  h 会话' : '') .. (menu.location ? '  y 复制定位' : '')
  # Reserve the main actions, the 1/5 counter and its padding before
  # clipping the path. Prefer whole folder names over a partial parent.
  var budget = menu.width - strwidth(compact) - 8
  # Keep the directory legible and existing shortcuts visible on narrow screens.
  var copy_hint = '  d 复制 cd'
  if menu.copy_dir && budget >= 18 + strwidth(extra .. copy_hint)
    extra ..= copy_hint
  endif
  if budget >= 12 + strwidth(extra)
    budget -= strwidth(extra)
  endif
  menu.name = Folder(menu, budget)
  menu.hints = empty(extra) ? [] : [actions .. extra .. '  r 刷新  F1  Esc',
    actions .. extra .. '  r 刷新  F1', actions .. extra .. '  F1', actions .. extra,
    compact .. extra .. '  F1', compact .. extra]
  menu.hints += [actions .. '  r 刷新  F1  Esc', actions .. '  r 刷新  F1',
    actions .. '  F1', compact .. '  r 刷新  F1', actions, compact]
    + (menu.embedded ? ['Tab s 内嵌', 'Tab s'] : ['Tab 切换'])
    + ['Tab  F1', 'Tab']
enddef

def Render(id: number, menu: dict<any>, current: number)
  if View.ShowGuide(menu, id, current)
    return
  endif
  var preview = has_key(menu, 'preview')
  var width = max([1, min([preview ? 54 : 84, &columns - 5])])
  menu.width = width
  menu.step = 0
  menu.pressed = ''
  Heading(menu)
  var lines: list<string> = []
  menu.row_buttons = {}
  var view = menu.location && has_key(menu, 'toolbar') && width >= 26
    && exists('*g:VimrcFinderClicks') && g:VimrcFinderClicks()
  var changed = preview ? !empty(menu.preview.modified) : &modified
  var label = width < 34 ? '[查看]' : changed ? '[查看磁盘]' : '[新窗查看]'
  var tail = strwidth(label) + 2
  for [i, host] in items(HOSTS)
    var here = host ==# menu.host
    var name = toupper(host[0]) .. host[1 :]
    var left = width < 20 ? printf('%d %s', i + 1, name) : printf('%d  %-6s', i + 1, name)
    # A running host may no longer be on PATH. Show both facts even
    # in narrow side-by-side editors.
    if here && width >= 18
      left ..= width < 20 ? ' 当前' : '  当前'
    endif
    var origin = empty(menu.rows[i]) ? '未找到' : menu.rows[i]
    if here && width < 18
      origin = '当前'
    elseif width < 24
      origin = empty(menu.rows[i]) ? '缺失' : origin ==# 'PATH' ? origin : '本地'
    endif
    if view && !empty(menu.rows[i])
      if strwidth(left .. origin) + tail >= width
        left = printf('%d %s', i + 1, name) .. (here ? ' 当前' : '')
        origin = origin ==# '本地构建' ? '本地' : origin
      endif
      var prefix = View.Pad(left, width - tail - strwidth(origin) - 1)
      add(lines, prefix .. ' ' .. origin .. '  ' .. label)
      menu.row_buttons[i + 1] = [width - strwidth(label), width]
    else
      add(lines, View.Aligned(left, origin, width))
    endif
  endfor
  View.MenuColors(id, ROW_COLORS)
  View.MenuList(menu, id, lines, current, max([1, &lines - 5]))
enddef

# A list may have been replaced without changing its window or buffer.
# Check both the selected preview and what the new process will read.
def SamePreview(menu: dict<any>): bool
  var preview = menu.preview
  if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
      || !getwinvar(preview.id, 'vimrc_text_preview', false) || !g:VimrcLocalTerminal()
      || !Location.Readable(preview.path, preview.target)
    return false
  endif
  var current = g:VimrcPreviewText(preview.path, preview.target)
  if current.lines !=# preview.lines
      || (current.buf > 0 && getbufvar(current.buf, '&modified')) != !empty(preview.modified)
    return false
  endif
  return current.buf == 0 || g:VimrcPreviewText(preview.path, preview.target, true).lines ==# menu.disk
enddef

# The clicked row, not the previously selected host, owns the action.
def ViewFile(menu: dict<any>, id: number, row: number)
  var host = HOSTS[row - 1]
  if !g:VimrcFinderClicks()
    return
  endif
  var origin = Origin(host)
  if empty(origin) || origin !=# menu.rows[row - 1]
    menu.rows = mapnew(HOSTS, (_, name) => Origin(name))
    Render(id, menu, row)
    g:VimrcWarn(empty(origin) ? '未找到 ' .. host : '宿主已变化，请重新选择')
    return
  endif
  popup_close(id)
  g:VimrcDismissedCell()
  if has_key(menu, 'preview')
    var preview = menu.preview
    if !SamePreview(menu)
      g:VimrcWarn('预览已变化，请重新预览')
      return
    endif
    # The owning diagnostic or log already reports a stale list.
    if !has_key(preview.browse, 'Target') || !empty(preview.browse.Target())
      Start(host, menu.path, preview)
    endif
    return
  endif
  if menu.source !=# [win_getid(), bufnr(), expand('%:p')] || !g:VimrcCanCopyLocation()
      || !Location.Readable(menu.source[2], menu.target)
    g:VimrcWarn('来源文件已变化，请重新选择终端')
    return
  endif
  Launch(host, menu.directory, menu.path, false, true)
enddef

def SwitchDirectory(menu: dict<any>, id: number)
  var path = Destination(!menu.directory)
  if empty(path)
    popup_close(id)
  else
    menu.directory = !menu.directory
    menu.path = path
    Render(id, menu, line('.', id))
  endif
enddef

def Activate(menu: dict<any>, id: number, action: string)
  if has_key(menu, 'preview') && action ==# 'Enter'
    ViewFile(menu, id, line('.', id))
    return
  endif
  if action ==# 'more' || action ==# 'back'
    menu.more = action ==# 'more'
    Render(id, menu, line('.', id))
    return
  endif
  if action ==# 'Tab' || action ==# 'directory'
    SwitchDirectory(menu, id)
    return
  endif
  if action ==# 'y' || action ==# 'h' || action ==# 'd'
    if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
      popup_close(id)
      g:VimrcWarn('来源窗口已变化，请重新选择终端')
    elseif action ==# 'y' && menu.location
      CopyLocation()
    elseif action ==# 'd' && menu.copy_dir
      CopyDirectory(menu.directory, menu.path)
    elseif action ==# 'h' && menu.sessions
      popup_close(id)
      simpleterminal#PickLocal()
    endif
    return
  endif
  var current = line('.', id)
  var host = HOSTS[current - 1]
  if action ==# 'r' || (action ==# 'Enter' && empty(Origin(host)))
    # Recheck every row after a missing launcher. A user may have installed
    # or moved another host while this menu was open.
    menu.rows = mapnew(HOSTS, (_, name) => Origin(name))
    Render(id, menu, current)
    if action ==# 'Enter'
      g:VimrcWarn(&columns >= 64 ? '未找到 ' .. host .. '，请用 jvide --doctor 检查路径，按 r 刷新'
        : '未找到，r 刷新')
    else
      var available = len(filter(copy(menu.rows), (_, origin) => !empty(origin)))
      g:VimrcInfo(printf('可用宿主 %d/%d', available, len(HOSTS)))
    endif
    return
  endif
  popup_close(id)
  if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
    g:VimrcWarn('来源窗口已变化，请重新选择终端')
  else
    Launch(host, menu.directory, menu.path, action ==# 's')
  endif
enddef

def HandleKey(menu: dict<any>, id: number, event: string): bool
  if View.GuideKey(menu, id, event, menu.help)
    return true
  endif
  if !has_key(menu, 'preview') && index(["\<Tab>", "\<S-Tab>", "\<Left>", "\<Right>"], event) >= 0
    SwitchDirectory(menu, id)
    return true
  endif
  var key = View.MenuKey(menu, id, event ==# 'j' ? "\<Down>" : event ==# 'k' ? "\<Up>" : event)
  if key ==# "\<Esc>" || key ==# "\<C-C>" || key ==# 'q'
    popup_close(id)
  elseif key =~# '^[1-5]$'
    Render(id, menu, str2nr(key))
  elseif key =~? '^[afe]$'
    # Keep the ordering and numeric shortcuts stable. Repeating an
    # initial cycles through its matches, including unavailable hosts.
    var at = line('.', id) - 1
    for step in range(1, len(HOSTS))
      var target = (at + step) % len(HOSTS)
      if HOSTS[target][0] ==? key
        Render(id, menu, target + 1)
        break
      endif
    endfor
  elseif key ==# 'r' || (key ==# 'h' && menu.sessions) || (key ==# 'y' && menu.location && !has_key(menu, 'preview'))
      || (key ==# 'd' && menu.copy_dir)
    Activate(menu, id, key)
  elseif key ==# 's' && menu.embedded
    Activate(menu, id, 's')
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    Activate(menu, id, 'Enter')
  endif
  return true
enddef

def CloseMenu()
  if has('popupwin')
    for id in popup_list()
      if getwinvar(id, 'jvide_terminals', false)
        popup_close(id)
      endif
    endfor
  endif
enddef

def g:VimrcPreviewTerminals(preview: dict<any>)
  if !g:VimrcLocalTerminal() || !g:VimrcFinderClicks() || empty(preview.target)
      || !Location.Readable(preview.path, preview.target)
    g:VimrcWarn('预览文件已变化或不可读')
    return
  endif
  Pick(false, preview)
enddef

def Pick(directory: bool, preview: dict<any> = {})
  if !has('popupwin')
    g:VimrcWarn('当前 Vim 不支持弹窗，请使用 :JVideTerminal 和 Tab 补全')
    return
  endif
  CloseMenu()
  var path = empty(preview) ? Destination(directory) : fnamemodify(preview.path, ':h')
  if empty(path)
    return
  endif
  var host = tolower(g:VimrcTerminalHost())
  var menu: dict<any> = {host: host, directory: directory, path: path, query: '', more: false,
    source: [win_getid(), bufnr(), expand('%:p')], rows: mapnew(HOSTS, (_, name) => Origin(name))}
  menu.Activate = Activate
  menu.heading_action = 'directory'
  menu.controls = [['Tab', ' 切换'], ['Enter', ' 新窗'], ['r', ' 刷新']]
  menu.embedded = empty(preview) && has('terminal') && exists(':SimpleTerminalNew') == 2 && g:VimrcLocalTerminal()
  menu.sessions = empty(preview) && g:VimrcHasLocalSessions()
  menu.location = !empty(preview) || g:VimrcCanCopyLocation()
  menu.target = empty(preview) && menu.location ? Location.PublicTarget(menu.source[2]) : ''
  menu.RowAction = ViewFile
  menu.copy_dir = empty(preview) && g:VimrcCanCopyDirectory()
  menu.help = copy(GUIDE)
  if menu.copy_dir
    add(menu.controls, ['d', ' 复制 cd'])
    insert(menu.help, 'd      复制所选目录的 cd 命令', 4)
  endif
  if !empty(preview)
    menu.preview = preview
    menu.disk = empty(preview.modified) ? preview.lines
      : g:VimrcPreviewText(preview.path, preview.target, true).lines
    if empty(menu.disk)
      g:VimrcWarn('磁盘版本不可预览')
      return
    endif
    menu.help = ['点击查看   在该终端只读打开磁盘版', 'Enter      在选中终端查看', 'Esc        返回原预览']
  elseif menu.location
    add(menu.controls, ['y', ' 复制定位'])
    insert(menu.help, 'y      复制在新窗口定位到当前文件行列的命令', 4)
    insert(menu.help, '点查看  在对应终端只读打开当前文件的磁盘版', 4)
  endif
  if menu.sessions
    add(menu.controls, ['h', ' 会话'])
    insert(menu.help, 'h      查找隐藏的内嵌终端', 4)
  endif
  if menu.embedded
    add(menu.controls, ['s', ' 内嵌'])
    insert(menu.help, 's      在 Vim 内新建本地 shell', 4)
    insert(menu.help, 'F8     隐藏或恢复内嵌终端', 5)
  endif
  var id = popup_menu([''], {
    filter: function(HandleKey, [menu]), mapping: false, drag: false, wrap: false,
  })
  if !empty(preview)
    popup_setoptions(id, {zindex: 260})
  endif
  setwinvar(id, 'jvide_terminals', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu, max([1, index(HOSTS, host) + 1]))
enddef

CloseMenu()
if exists(':JVideCopyLocation') != 2
  command JVideCopyLocation call CopyLocation()
endif

if exists(':JVideCopyDirectory') != 2
  command -bang JVideCopyDirectory call CopyDirectory('<bang>' ==# '!')
endif

if exists(':JVideTerminals') != 2
  command -bang JVideTerminals call Pick('<bang>' ==# '!')
endif

if exists(':JVideTerminal') != 2
  command -nargs=? -bang -complete=customlist,CompleteHost JVideTerminal call Launch(<q-args>, '<bang>' ==# '!')
endif
