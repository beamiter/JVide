vim9script

# Labels are fixed. No filenames, shell output or user-defined text go
# into a statusline expression or the delayed release command.
const NAMES = ['', '‹', '›', '预览', '打开', '日志', '原终端', '刷新', '清除', '关闭', '返回', 'E', 'W']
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
def Severities(bar: dict<any>, panel: dict<any>, start: number, room: number)
  var x = start
  var links = panel.step || (!panel.active && index(panel.actions, '预览') >= 0)
  for kind in ['E', 'W']
    var count = len(panel.by_kind[kind])
    if !count
      continue
    endif
    var text = kind .. ' ' .. count
    var color = kind ==# 'E' ? '%#SimpleLineDiagError#' : '%#SimpleLineDiagWarn#'
    var width = strwidth(text) + (links ? 3 : 1)
    if x - start + width > room
      break
    endif
    bar.text ..= ' ' .. (links ? Button(bar, x + 1, kind, '[' .. text .. ']', color) : color .. text .. BODY)
    x += width
  endfor
enddef

# Compute available space in cells, never bytes. Reserve navigation and
# the way back first. The caller orders the other actions by importance.
export def Render(panel: dict<any>, width: number, mouse: dict<number>): dict<any>
  var bar = {text: '', mouse: mouse, action: 0}
  var title = width < 48 ? panel.short : panel.title
  var pos = panel.pos
  var left = strwidth(title) + 2
  var head = panel.active ? '%#SimpleLineNormal#' : BODY
  if left + strwidth(pos) + 2 > width
    bar.text = BODY .. (empty(pos) ? title : pos)
    return bar
  endif
  bar.text = head .. ' ' .. title .. ' ' .. BODY
  if panel.step && width - left - strwidth(pos) >= 17
    bar.text ..= Button(bar, left + 1, '‹', ' ‹ ') .. pos
    left += strwidth(' ‹ ' .. pos)
    bar.text ..= Button(bar, left + 1, '›', ' › ')
    left += strwidth(' › ')
  elseif !empty(pos)
    bar.text ..= ' ' .. pos
    left += 1 + strwidth(pos)
  endif
  var room = width - left - 1
  var buttons: list<string> = []
  for name in panel.actions
    var size = strwidth(name) + 3
    if size <= room
      add(buttons, name)
      room -= size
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
