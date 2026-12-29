vim9script

import '../workbench/picker_view.vim' as View

# Labels are fixed. No filenames, shell output or user-defined text go
# into a statusline expression or the delayed release command.
const NAMES = ['', '‹', '›', '预览', '打开', '日志', '列表', '原终端', '刷新', '清除', '更多', '关闭', '返回', 'E', 'W']
const BODY = '%#SimpleLineMid#'
const LINK = '%#SimpleLinePos#'

export def Name(id: number): string
  return get(NAMES, id, '')
enddef

# Use the same cell widths for painting and hit testing, including for
# 'ambiwidth=double'. When checking a press, also check the actual screen:
# a custom filetype layout or a stale redraw may not show these controls.
def Match(point: dict<number>, start: number, label: string): bool
  var x = start
  for c in label
    if screenstring(point.screenrow, point.screencol - point.wincol + x) !=# c
      return false
    endif
    x += strwidth(c)
  endfor
  return true
enddef

def Button(bar: dict<any>, x: number, name: string, text: string, color: string = LINK): string
  var point = bar.mouse
  if !empty(point) && point.wincol >= x && point.wincol < x + strwidth(text) && Match(point, x, text)
    bar.action = index(NAMES, name)
  endif
  return color .. text .. BODY
enddef

# Hide zero counts. A single result is still useful in the source window,
# where clicking it takes the user back to the diagnostic's exact position.
def SeverityLinks(panel: dict<any>): bool
  return panel.step || (!panel.active && index(panel.actions, '预览') >= 0)
enddef

def Severities(bar: dict<any>, panel: dict<any>, start: number, room: number)
  var x = start
  var links = SeverityLinks(panel)
  for kind in ['E', 'W']
    var count = len(panel.by_kind[kind])
    if !count
      continue
    endif
    var text = kind .. ' ' .. count
    var color = kind ==# 'E' ? '%#SimpleLineDiagError#' : '%#SimpleLineDiagWarn#'
    var width = strwidth(text) + (links ? 3 : 1)
    if x - start + width > room
      if links
        add(bar.more, kind)
      endif
      continue
    endif
    bar.text ..= ' ' .. (links ? Button(bar, x + 1, kind, '[' .. text .. ']', color) : color .. text .. BODY)
    x += width
  endfor
enddef

# Compute available space in cells, never bytes. Reserve navigation and
# the way back first. The caller orders the other actions by importance.
export def Render(panel: dict<any>, width: number, mouse: dict<number>): dict<any>
  var bar = {text: '', mouse: mouse, action: 0, more: []}
  var title = width < 48 ? panel.short : panel.title
  var pos = panel.pos
  # On narrow splits trade the static heading for navigation and an exit.
  var actions = len(panel.actions) > 1 ? 14 : 7
  var nav = panel.step ? strwidth(' ‹  › ') : 1
  if !empty(pos) && width < strwidth(title .. pos) + 3 + nav + actions
    title = ''
  endif
  # A long position in a narrow split must not displace the only action.
  if !empty(panel.actions) && width < strwidth(title .. pos) + 10
    title = ''
    if width < strwidth(pos) + 9
      pos = matchstr(pos, '^[^/]*')
      if width < strwidth(pos) + 9
        pos = ''
      endif
    endif
  endif
  var left = empty(title) ? 0 : strwidth(title) + 2
  var head = panel.active ? '%#SimpleLineNormal#' : BODY
  if left + strwidth(pos) + 2 > width
    bar.text = BODY .. (empty(pos) ? View.Pad(title, width) : strcharpart(pos, 0, width))
    return bar
  endif
  bar.text = empty(title) ? BODY : head .. ' ' .. title .. ' ' .. BODY
  if panel.step && width - left - strwidth(pos) >= nav + actions + 1
    bar.text ..= Button(bar, left + 1, '‹', ' ‹ ') .. pos
    left += strwidth(' ‹ ' .. pos)
    bar.text ..= Button(bar, left + 1, '›', ' › ')
    left += strwidth(' › ')
  else
    if !empty(pos)
      bar.text ..= ' ' .. pos
      left += 1 + strwidth(pos)
    endif
    if panel.step
      extend(bar.more, ['‹', '›'])
    endif
  endif
  var room = width - left - 1
  var buttons: list<string> = []
  var needed = 0
  for name in panel.actions
    needed += strwidth(name) + 3
  endfor
  if !empty(panel.by_kind) && SeverityLinks(panel)
    for entries in values(panel.by_kind)
      if !empty(entries)
        needed += 5 + strlen(string(len(entries)))
      endif
    endfor
  endif
  if has('popupwin') && (needed > room || !empty(bar.more)) && room >= 7
    add(buttons, '更多')
    room -= 7
  endif
  for name in panel.actions
    var size = strwidth(name) + 3
    if size <= room
      add(buttons, name)
      room -= size
    else
      add(bar.more, name)
    endif
  endfor
  # Keep the order fixed as buttons appear and disappear across widths.
  sort(buttons, (a, b) => index(NAMES, a) - index(NAMES, b))
  var detail = panel.detail
  if !empty(detail) && strwidth(detail) + 2 <= room
    bar.text ..= '  ' .. detail
  elseif !empty(panel.by_kind)
    Severities(bar, panel, left + 1, room)
  endif
  bar.text ..= '%='
  var x = left + room + 2
  for name in buttons
    var text = '[' .. name .. ']'
    bar.text ..= Button(bar, x, name, text) .. ' '
    x += strwidth(text) + 1
  endfor
  return bar
enddef

const LABELS = {'‹': '上一条', '›': '下一条', 'E': '下一处错误', 'W': '下一处警告',
  '日志': '查看构建日志', '列表': '定位诊断列表', '预览': '预览源码', '打开': '打开源码', '原终端': '回到原终端',
  '刷新': '刷新诊断', '清除': '清除本次诊断', '关闭': '收起列表', '返回': '返回原处'}

const CLOSE = '[×]'

# Commit a single click only on release in the original cell. A drag,
# resize or unrelated key must never turn into a list clear.
def MoreKey(menu: dict<any>, id: number, key: string): bool
  var press = menu.press
  menu.press = []
  if key ==# "\<LeftMouse>" || key ==# "\<LeftRelease>"
    var point = getmousepos()
    var pos = popup_getpos(id)
    var row = point.line
    var right = pos.col + pos.width - 1
    if point.winid != id || (point.screenrow == pos.line && point.screencol < right
        && point.screencol >= right - strwidth(CLOSE))
      # Consume both events on [×] or outside. Vim's own close
      # button would pass the release through to the list underneath.
      row = 0
    elseif row <= 0 || row > len(menu.actions) || point.screencol < pos.core_col
        || point.screencol >= pos.core_col + pos.core_width
      return true
    endif
    var cell = [row, point.screenrow, point.screencol]
    if key ==# "\<LeftMouse>"
      menu.press = cell
      if row > 0
        win_execute(id, 'call cursor(' .. row .. ', 1)')
      endif
    elseif press == cell
      popup_close(id, row)
    endif
  elseif index(["\<Esc>", "\<C-C>", 'q'], key) >= 0
    popup_close(id)
  elseif key ==# "\<CR>"
    popup_close(id, line('.', id))
  elseif index(["\<ScrollWheelDown>", "\<Down>", "\<ScrollWheelUp>", "\<Up>"], key) >= 0
    popup_filter_menu(id, index(["\<ScrollWheelDown>", "\<Down>"], key) >= 0 ? "\<Down>" : "\<Up>")
  endif
  return true
enddef

def Choose(actions: list<string>, Select: func, id: number, row: number)
  if row > 0 && row <= len(actions)
    Select(actions[row - 1])
  endif
enddef

export def More(panel: dict<any>, press: list<number>, Select: func)
  var actions = Render(panel, winwidth(press[1]), {}).more
  if empty(actions)
    return
  endif
  # Group navigation first and keep clearing last, away from the default row.
  var order = ['‹', '›', 'E', 'W', '预览', '打开', '日志', '列表', '原终端', '刷新', '关闭', '返回', '清除']
  sort(actions, (a, b) => index(order, a) - index(order, b))
  var rows: list<string> = []
  for name in actions
    var count = has_key(panel.by_kind, name) ? ' ' .. len(panel.by_kind[name]) : ''
    add(rows, LABELS[name] .. count)
  endfor
  var menu = {actions: actions, press: []}
  var width = max([10] + mapnew(rows, (_, row) => strwidth(row)))
  var title = View.Pad(' ' .. panel.short, width + 2 - strwidth(CLOSE)) .. CLOSE
  var id = popup_menu(rows, {
    pos: 'botright', line: max([1, press[-2] - 1]), col: min([&columns, press[-1] + 4]),
    title: title, minwidth: width, padding: [0, 1, 0, 1], close: 'none',
    maxheight: max([1, press[-2] - 3]), mapping: false, wrap: false, drag: false,
    filter: function(MoreKey, [menu]), callback: function(Choose, [actions, Select]),
  })
  setwinvar(id, 'jvide_diagnostic_menu', true)
  View.SetupMenu(id, menu, (_) => popup_close(id))
enddef
