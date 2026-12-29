vim9script

import './arguments.vim' as Args
import './preview_search.vim' as Search
import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

const HINTS = ['Ctrl-L 预览  Enter 重开  Ctrl-D 移除记录  F1 帮助  Esc 返回',
  'Ctrl-L 预览  Enter 重开  F1  Esc', 'Ctrl-L 预览  F1  Esc', 'F1  Esc', 'Esc']
const FILTER_HINTS = ['Ctrl-L 预览  Enter 重开  ^U 清空  F1 帮助  Esc 返回',
  'Ctrl-L 预览  Enter 重开  ^U 清空  F1', 'Ctrl-L 预览  ^U 清空  F1', 'Ctrl-L 预览  ^U', '^U  F1', 'F1']
const EMPTY_HINTS = ['^U 清空  F1 帮助  Esc 返回', '^U 清空  F1  Esc', '^U 清空', '^U']
const GUIDE = ['输入   按路径筛选', '↑ ↓    选择文件', 'Enter  重开选中文件', '双击   重开选中文件',
  'Ctrl-L 预览关闭位置', '[ ]    在预览中切换文件', 'Ctrl-V 左右分屏重开', 'Ctrl-X 上下分屏重开',
  'Ctrl-T 新标签页重开', 'Ctrl-D 仅移除记录', 'Ctrl-U 清空筛选', 'Esc    返回']

def Editor(): bool
  return empty(win_gettype()) && empty(&buftype) && buflisted(bufnr())
    && !&diff && !&previewwindow
enddef

def Describe(entry: dict<any>, loaded: dict<bool>): dict<any>
  var remote = entry.name =~# '^remote://'
  var path = Card.Display(remote ? entry.name : fnamemodify(entry.name, ':~:.'))
  var missing = !remote && !has_key(loaded, entry.name)
    && (getftype(resolve(entry.name)) !=# 'file' || !filereadable(entry.name))
  var note = missing ? '缺失' : remote ? '远程' : get(loaded, entry.name, false) ? '已打开' : ''
  var at = printf('%d:%d', entry.view.lnum, entry.view.col + 1)
  return {path: path, name: entry.name, serial: entry.serial, missing: missing, note: note, at: at,
    lnum: entry.view.lnum, column: entry.view.col + 1}
enddef

# Retain both ends so src/account.txt and tests/account.txt stay distinct.
# This menu also runs without the bundled runtime on 'runtimepath'.
def FitPath(path: string, width: number): string
  if strwidth(path) <= width
    return path
  endif
  # Bound the work for deep paths. Leave at least one more character
  # than can fit in the suffix so Clip emits its ellipsis.
  var head = ''
  for ch in split(strcharpart(path, 0, width / 3, true), '\zs')
    if strwidth(head .. ch) > width / 3
      break
    endif
    head ..= ch
  endfor
  var room = width - strwidth(head)
  var start = max([0, strchars(path, true) - room - 1])
  return head .. Card.Clip(strcharpart(path, start, room + 1, true), room, true)
enddef

# Repeated matches on one line share a block. Locate each term once per
# block, keeping the import's original byte column for opening and export.
def FilterCode(menu: dict<any>, words: list<string>)
  var scope = menu.code
  if !has_key(scope, 'words') || scope.words !=# words
    var term = get(words, 0, '')
    scope.words = words
    for block in scope.blocks
      block.visible = true
      var first = -1
      for word in words
        var hit = stridx(block.folded, word)
        if hit < 0
          block.visible = false
          break
        elseif first < 0
          first = hit
        endif
      endfor
      if block.visible && (!has_key(block, 'term') || block.term !=# term)
        block.term = term
        var start = 0
        var stop = 0
        if first >= 0 && block.ascii
          start = first
          stop = start + strlen(term)
        elseif first >= 0
          [start, stop] = Search.Span(block.text, block.folded, first, first + strlen(term))
        endif
        # Backspacing can make space for context that was clipped earlier.
        if get(block, 'start', -1) != start || stop - start < strlen(block.hit)
            || (block.size > 0 && stop - start > block.snippet.shown)
          block.size = 0
          block.start = start
        endif
        block.hit = strpart(block.text, start, stop - start)
      endif
    endfor
  endif
  filter(menu.rows, (_, row) => scope.entries[string(row.index)].block.visible)
enddef

def Prefix(row: dict<any>): string
  var prefix = empty(row.note) ? '' : row.note .. ' '
  if !empty(get(row, 'exact', ''))
    prefix ..= '原匹配 '
  endif
  return get(row, 'marked', false) ? '*' .. prefix : prefix
enddef

def Label(row: dict<any>, width: number): string
  var prefix = Prefix(row)
  var room = width - strwidth(row.at) - 2 - strwidth(prefix)
  if has_key(row, 'index') && room < 8
    return Card.Clip(prefix, width) .. FitPath(row.path, max([0, width - strwidth(prefix)]))
  endif
  if !has_key(row, 'index') && (room < 8 || (width < 34 && strwidth(row.path) > room))
    var mark = row.missing && width >= 5 ? '! ' : ''
    return mark .. FitPath(row.path, width - strwidth(mark))
  endif
  return prefix .. View.Pad(FitPath(row.path, room), room) .. '  ' .. row.at
enddef

# Reserve room for the entire word and clip the surrounding context first.
# Only the small neighborhood being displayed needs tab/control expansion.
def Snippet(block: dict<any>, size: number): dict<any>
  if empty(block.text)
    return {text: '〈空行〉', offset: 0, shown: 0}
  endif
  var index = block.start == 0 ? 0 : charidx(block.text, block.start)
  var start = max([0, index - size - 1])
  var before = Card.Display(strcharpart(block.text, start, index - start, true))
  var after = Card.Display(strcharpart(block.text, index, size + 1, true))
  var room = size - strwidth(block.hit)
  if room >= 0 && room < strwidth('…')
    return {text: block.hit, offset: 0, shown: strlen(block.hit)}
  endif
  var context = max([size / 3, size - strwidth(after)])
  var left = Card.Clip(before, max([0, min([room - strwidth('…'), context])]), true)
  var right = Card.Clip(after, size - strwidth(left))
  var shown = strlen(right) - (right ==# after ? 0 : strlen('…'))
  return {text: left .. right, offset: strlen(left), shown: shown}
enddef

def CodeLabel(row: dict<any>, width: number, entry: dict<any>): dict<any>
  var block = entry.block
  var prefix = Prefix(row)
  var target = empty(row.digest) || !empty(row.exact) ? row.at
    : (!row.batch ? '手选 ' : row.anchor == 0 ? '命中 ' : '') .. row.at
  # Refining the first word only changes the property's length until
  # the hit moves or reaches the ellipsis.
  var length = strlen(block.hit)
  if entry.width == width && entry.start == block.start && entry.prefix ==# prefix
      && entry.target ==# target && length >= entry.line.props[0].length && length <= entry.shown
    entry.line.props[0].length = length
    return entry.line
  endif
  var room = width - strwidth(target) - 2 - strwidth(prefix)
  if room < 8
    return View.Line(Label(row, width))
  endif
  var path_width = room >= 22 ? min([strwidth(row.path), room / 3]) : 0
  var budget = room - strwidth(block.hit) - 2
  var path_size = min([path_width, budget])
  var path = path_size > 0 ? FitPath(row.path, path_size) .. '  ' : ''
  var size = room - strwidth(path)
  if block.size != size
    block.snippet = Snippet(block, size)
    block.size = size
  endif
  var snippet = block.snippet
  var line = View.Line(prefix .. path .. View.Pad(snippet.text, size) .. '  ' .. target)
  View.Mark(line, 'IncSearch', strlen(prefix .. path) + snippet.offset + 1, min([length, snippet.shown]))
  entry.width = !empty(line.props) && budget >= path_width ? width : 0
  entry.start = block.start
  entry.prefix = prefix
  entry.target = target
  entry.line = line
  entry.shown = snippet.shown
  return line
enddef

# The input field and buttons share the title. Reserve the right edge
# before clipping a long search so neither the caret nor a filename can
# overlap a button. Never make removal a mouse action.
def HistoryHeading(menu: dict<any>, at: number)
  var row = get(menu.rows, at - 1, {})
  var can_open = !empty(row) && !row.missing
  var local = can_open && row.name !~# '^remote://'
  var split = local && !&scrollbind && !&cursorbind
  var width = menu.width
  var close = [width < 39 ? '[×]' : '[返回]', 'Esc']
  var help = ['[?]', 'F1']
  var clear = empty(menu.query) ? [] : [['[清空]', '^U']]
  var main: list<list<string>> = []
  if local
    add(main, ['[预览]', 'Ctrl-L'])
  endif
  if can_open
    add(main, ['[重开]', 'Enter'])
  endif
  var extra = split ? [['[左右分屏]', 'Ctrl-V'], ['[上下分屏]', 'Ctrl-X'], ['[新页]', 'Ctrl-T']] : []
  var count = len(menu.rows)
  var counter = count > 0 ? printf('%d/%d ', at, count) : ''
  var choices = clear + main + extra + [help, close]
  var gap = ' '
  var reserve = width >= 65 ? (empty(clear) ? 20 : 15) : min([9, max([7, width - 24])])
  if !split
    menu.more = false
  elseif menu.more
    if width < 35
      extra = [['[左右]', 'Ctrl-V'], ['[上下]', 'Ctrl-X'], ['[新页]', 'Ctrl-T']]
    endif
    choices = extra + [help, ['[返回]', 'back']]
    reserve = 0
  elseif strwidth(join(mapnew(choices, (_, item) => item[0]), gap)) + reserve > width
    choices = clear + main + [[width < 39 ? '[…]' : '[更多]', 'more'], close]
  endif
  var cells = 0
  for choice in choices
    cells += strwidth(choice[0])
  endfor
  # Spend the gaps and counter before dropping a complete action.
  if cells + len(choices) - 1 + reserve > width
    gap = ''
  endif
  while len(choices) > 1 && cells + reserve > width
    var drop = menu.more || !split ? -2 : !empty(clear) ? 0 : max([0, len(choices) - 3])
    cells -= strwidth(remove(choices, drop)[0])
    clear = []
  endwhile
  var room = width - cells - (len(choices) - 1) * strlen(gap)
  if room < max([9, reserve]) + strwidth(counter)
    counter = ''
  endif
  var title = ''
  if room >= 7 + strwidth(counter)
    var name = room - strwidth(counter) >= 20 ? '最近关闭' : '历史'
    title = View.MenuTitle(menu, name, room, counter, [], menu.prompt)
  else
    menu.field = {}
    menu.buttons = {}
    title = repeat(' ', max([0, room - strwidth(counter)])) .. counter
  endif
  for [label, action] in choices
    var x = strwidth(title) + 1
    if x + strwidth(label) - 1 <= width
      menu.buttons[action] = [x, x + strwidth(label)]
      title ..= label .. gap
    endif
  endfor
  menu.toolbar = trim(title, ' ', 2)
enddef

def Render(id: number, menu: dict<any>, current: number = 1, keep: dict<any> = {})
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  var width = max([1, min([76, &columns - 5])])
  menu.width = width
  menu.name = menu.args ? '参数列表' : width >= 34 ? '最近关闭' : '重开'
  menu.step = 0
  var previous = get(get(menu, 'rows', []), line('.', id) - 1, {})
  var code = has_key(menu, 'code')
  menu.rows = copy(code ? menu.code.rows : menu.all)
  if menu.args
    if !empty(menu.file)
      filter(menu.rows, (_, row) => row.name ==# menu.file)
    endif
    if menu.marked == 0
      menu.only_marked = false
    elseif menu.only_marked
      filter(menu.rows, (_, row) => row.marked)
    endif
  endif
  var words = split(tolower(menu.query))
  if code
    FilterCode(menu, words)
  else
    for word in words
      filter(menu.rows, (_, row) => stridx(row.folded, word) >= 0)
    endfor
  endif
  # Filtering and moving between previews often reuse almost every label.
  var lines: list<any> = []
  for row in menu.rows
    if code
      add(lines, CodeLabel(row, width, menu.code.entries[string(row.index)]))
      continue
    endif
    if get(row, 'width', 0) != width
      row.label = Label(row, width)
      row.width = width
    endif
    add(lines, row.label)
  endfor
  if menu.args && menu.marked > 0
    menu.name = printf(menu.only_marked ? '仅标记 %d' : '已选 %d', menu.marked)
    menu.hints = menu.local ? Args.EXCERPTS : Args.MARKED
  elseif menu.args
    menu.hints = Args.HINTS
  else
    menu.hints = empty(menu.query) ? HINTS : FILTER_HINTS
  endif
  if menu.args && (!empty(menu.file) || menu.only_marked)
    if !empty(menu.file)
      menu.name = menu.marked > 0 ? '本文件 · ' .. menu.name : '本文件'
    endif
    menu.hints = menu.local && menu.marked > 0
      ? ['Ctrl-L 预览  Ctrl-Y 复制  Ctrl-Q 导出  ^U 清空  F1', 'Ctrl-Y 复制  ^U 清空  F1'] + Args.SCOPED
      : Args.SCOPED
  endif
  if menu.args && menu.review
    menu.controls = menu.review_controls + [['Ctrl-J', code ? ' 返回' : ' 搜代码']]
    menu.hints = (menu.marked > 0 ? Args.REVIEW_MARKED : Args.REVIEW_HINTS) + menu.hints
    if menu.matches && !menu.marked
      menu.hints = (menu.multi ? Args.MULTI_HINTS : Args.MATCH_HINTS) + menu.hints
    endif
    if get(menu, 'skipped', 0) > 0
      menu.name ..= printf(' · 跳过 %d 纯删', remove(menu, 'skipped'))
    endif
  endif
  if empty(lines)
    menu.hints = menu.args && menu.marked > 0 ? ['Ctrl-Q 导出  Ctrl-K 位置列表  ^U 清空  F1',
      'Ctrl-Q 导出  ^U 清空  F1'] + EMPTY_HINTS : EMPTY_HINTS
    add(lines, Card.Clip(menu.history_ui ? '无匹配，请修改或清空筛选' : '无匹配  Ctrl-U 清空', width))
  endif
  if code
    menu.name = menu.name ==# '参数列表' ? '搜代码' : '搜代码 · ' .. menu.name
    var actions = empty(menu.rows) ? ['Ctrl-J 返回  ^U 清空  F1']
      : menu.marked > 0 ? ['Ctrl-J 返回 Ctrl-S 选块 Ctrl-Y 复制 Ctrl-Q 导出 F1', 'Ctrl-J 返回 Ctrl-Y 复制 F1']
      : ['Ctrl-J 返回 Ctrl-L 预览 Ctrl-S 选块 Ctrl-Q 导出 F1', 'Ctrl-J 返回 Ctrl-S 选块 F1']
    if !empty(menu.rows) && !empty(words)
      add(menu.controls, ['F2', ' 标命中'])
      var primary = menu.marked > 0 ? 'Ctrl-Y 复制' : 'Ctrl-S 选块'
      actions = ['F2 标命中 ' .. primary .. ' Ctrl-J 返回 Ctrl-Q 导出 F1',
        'F2 标命中 ' .. primary .. ' Ctrl-J 返回 F1', 'F2 标命中 Ctrl-J 返回 F1'] + actions
      if menu.multi
        add(menu.controls, ['F5', ' 多选首词'])
        actions = ['F5 多选首词 F2 标命中 ' .. primary .. ' Ctrl-J 返回 F1',
          'F5 多选首词 F2 标命中 Ctrl-J 返回 F1', 'F5 多选首词 Ctrl-J 返回 F1', 'F5 多选首词 F1'] + actions
      endif
    endif
    menu.hints = actions + ['Ctrl-J 返回  F1', 'Ctrl-J 返回'] + menu.hints
  endif
  if menu.args && !empty(menu.tree) && (menu.marked > 0 || !empty(menu.rows))
    var main = code ? 'Ctrl-J 返回' : menu.marked > 0 ? 'Ctrl-Q 导出' : 'Ctrl-L 预览'
    if !code && menu.review && menu.matches && menu.multi && !menu.marked
      main = 'F4 直接多选 Ctrl-J 搜代码'
    endif
    menu.hints = [substitute(menu.hints[0], 'F1$', 'F6 文件树 F1', ''),
      main .. ' F6 文件树 F1'] + menu.hints
  endif
  View.MenuColors(id, [['WarningMsg', '\%(缺失 \|! \|无匹配 \)'], ['LineNr', '.*  \zs\d\+[:–]\d\+$']])
  var at = max([1, min([len(lines), current])])
  # An empty intersection has only a placeholder. Keep the last actual
  # occurrence across further edits, toggles and redraws until rows return.
  var anchor = keep
  if menu.args && empty(menu.rows) && !empty(previous)
    menu.hidden = previous
  elseif !empty(menu.rows) && has_key(menu, 'hidden')
    anchor = remove(menu, 'hidden')
  endif
  if !empty(anchor) && !empty(menu.rows)
    # When a row disappears, prefer the next surviving occurrence.
    var next = indexof(menu.rows, (_, row) => row.index >= anchor.index)
    at = next < 0 ? len(menu.rows) : next + 1
  endif
  if menu.history_ui
    HistoryHeading(menu, at)
  endif
  View.MenuList(menu, id, lines, at, max([1, min([12, &lines - 5])]))
  if !empty(menu.blocked)
    Notice(menu, id, menu.blocked)
  endif
enddef

# Only a deliberate edit, retry or dismissal ends a failed batch. Timer
# events, idle input, mouse motion and resize can all redraw the picker.
def Update(id: number, menu: dict<any>, at: number, keep: dict<any> = {})
  menu.blocked = ''
  Render(id, menu, at, keep)
enddef

def Current(menu: dict<any>): bool
  return Editor() && menu.source == [win_getid(), bufnr(), b:changedtick]
enddef

def Available(menu: dict<any>, row: dict<any>): bool
  if menu.args
    return Args.Available(menu)
  endif
  return indexof(g:vimrc_closed_buffers, (_, entry) =>
    entry.serial == row.serial && entry.name ==# row.name) >= 0
enddef

# A preview may have stayed open through a refresh or a change of focus.
def Active(menu: dict<any>, id: number, row: dict<any>): bool
  if !getwinvar(id, menu.flag, false) || !Current(menu)
      || get(menu.rows, line('.', id) - 1, {}) !=# row || !Available(menu, row)
    g:VimrcWarn(menu.args ? '参数列表已变化，请重新打开' : '关闭记录已变化，请重新打开历史')
    return false
  endif
  return true
enddef

def Visit(menu: dict<any>, id: number, row: dict<any>, split: string = '', Place: func = null_function)
  if !Active(menu, id, row)
    return
  endif
  try
    if menu.args
      if Place == null_function
        var error = Args.CheckPositions([row])
        if !empty(error)
          Notice(menu, id, error)
          return
        endif
      endif
      if !Args.Visit(row, split, Place != null_function)
        return
      endif
    else
      g:VimrcReopenBuffer(row.serial, split)
    endif
    # Vim resolves tab-local popup IDs only in their original tab. Wait
    # for a successful open so a missing file keeps the filtered list.
    if split ==# 'tabedit'
      win_execute(menu.source[0], 'call popup_close(' .. id .. ')')
    else
      popup_close(id)
    endif
    if Place != null_function
      Place()
    endif
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('没有足够空间分屏')
  catch
    g:VimrcWarn(!menu.args && row.missing ? '文件已不存在，可按 Ctrl-D 移除记录' : v:exception)
  finally
    redrawtabline
  endtry
enddef

def Pick(menu: dict<any>, id: number, row: dict<any>, preview: number,
    lnum: number, column: number, snapshot: dict<any>)
  if !getwinvar(preview, 'vimrc_text_preview', false) || !Active(menu, id, row)
    return
  endif
  Args.Pick(menu, row, lnum, column, snapshot)
  popup_close(preview)
  Update(id, menu, line('.', id))
enddef

def Preview(menu: dict<any>, id: number, at: number, previous: number = 0): number
  var row = menu.rows[at - 1]
  if !(menu.args && previous > 0) && !Available(menu, row)
    g:VimrcWarn(menu.args ? '参数列表已变化，请重新打开' : '关闭记录已变化，请重新打开历史')
    return 0
  endif
  var browse: dict<any> = len(menu.rows) > 1
    ? {at: at, count: len(menu.rows), previous: previous, Move: function(Browse, [menu, id, row])} : {}
  if menu.args
    browse.Pick = function(Pick, [menu, id, row])
    browse.anchor = row.anchor
    browse.anchor_column = row.anchor_column
    if has_key(row.pos, 'hunk')
      browse.hunk = row.pos.hunk
      browse.hunk_digest = row.pos.hunk_digest
      browse.match_column = get(row.pos, 'match_column', 0)
    endif
    browse.digest = row.digest
    browse.key = string(row.index)
    browse.quiet = previous > 0
  endif
  return g:VimrcShowTextPreview(row.name, row.lnum, row.column,
    function(Visit, [menu, id, row]), menu.args ? '参数列表' : '最近关闭', browse)
enddef

def Browse(menu: dict<any>, id: number, row: dict<any>, preview: number, delta: number)
  if !Active(menu, id, row)
    return
  endif
  var count = len(menu.rows)
  # An argument list from Git can include missing files or assets.
  # Match the tree's four-file read limit. Active() already verified the
  # argument list. Keep the old selection until a snapshot succeeds.
  var start = line('.', id) - 1
  for step in range(1, menu.args ? min([count - 1, 4]) : 1)
    var at = (start + step * delta + count) % count + 1
    if Preview(menu, id, at, preview) > 0
      Render(id, menu, at)
      popup_close(preview)
      return
    endif
  endfor
  if menu.args
    g:VimrcWarn('相邻参数无法预览，请返回列表选择')
  endif
enddef

# Keep the query editable after a notice. Narrow titles may have no
# room for a caret, so remove hidden click targets until the next edit.
def Notice(menu: dict<any>, id: number, note: string)
  if strwidth(note) + 12 > menu.width
    menu.buttons = {}
    menu.field.hits = []
    popup_setoptions(id, {title: Card.Clip(note, menu.width)})
  else
    popup_setoptions(id, {title: View.MenuTitle(menu, note, menu.width, '', ['F1'], menu.prompt)})
  endif
enddef

const MARK_FILTERS = {'Shift-F2': 'repeated', 'Shift-F3': 'single', 'Shift-F6': 'first'}

def Activate(menu: dict<any>, id: number, action: string)
  var at = line('.', id)
  var row = get(menu.rows, at - 1, {})
  if action ==# 'more' || action ==# 'back'
    menu.more = action ==# 'more'
    Render(id, menu, at)
    return
  endif
  if !empty(menu.blocked) && index(['Ctrl-Y', 'Ctrl-Q', 'Ctrl-K', 'F6', 'F8'], action) >= 0
    Notice(menu, id, menu.blocked)
    return
  elseif action ==# 'F7' || has_key(MARK_FILTERS, action)
    if menu.args && Active(menu, id, row)
      var result: dict<any>
      if action ==# 'F7'
        if indexof(menu.rows, (_, item) => item.marked) < 0
          Notice(menu, id, '请先标记可见参数')
          return
        endif
        var args = ''
        try
          args = input('筛选标记（如 2、line odd、!file -1、line #2:） ')
        catch /^Vim:Interrupt$/
          return
        endtry
        # Timers and command-line mappings can change the source while typing.
        if empty(args) || !Active(menu, id, row)
          return
        endif
        result = Args.SliceMarks(menu, row, args)
      else
        result = Args.FilterMarks(menu, row, MARK_FILTERS[action])
      endif
      if empty(result.error)
        Update(id, menu, at, result.keep)
      else
        Notice(menu, id, result.error)
      endif
    endif
  elseif action ==# 'Shift-F9' || action ==# 'Shift-F10'
    if menu.args && Active(menu, id, row)
      var error = Args.Replay(menu, action ==# 'Shift-F10')
      if empty(error)
        Update(id, menu, at, row)
      else
        Notice(menu, id, error)
      endif
    endif
  elseif action ==# '^U'
    # Clearing the filter should leave the last previewed file selected.
    var scoped = menu.args && (!empty(menu.file) || menu.only_marked || has_key(menu, 'code'))
    if menu.args
      if has_key(menu, 'code')
        Args.LeaveCode(menu)
      endif
      menu.file = ''
      menu.only_marked = false
    endif
    var selected = empty(row) ? 1 : index(menu.all, row) + 1
    if View.EditQuery(menu, "\<C-U>") || scoped
      Update(id, menu, selected)
    endif
  elseif action ==# 'Ctrl-J'
    if menu.args && menu.review && Active(menu, id, row)
      if has_key(menu, 'code')
        Args.LeaveCode(menu)
      else
        var error = Args.CodeScope(menu)
        if !empty(error)
          menu.blocked = error
          Notice(menu, id, error)
          return
        endif
      endif
      Update(id, menu, at, row)
    endif
  elseif action ==# 'Ctrl-F' || action ==# 'Ctrl-R'
    if !menu.args
      return
    endif
    if action ==# 'Ctrl-F'
      menu.file = empty(menu.file) ? get(row, 'name', '') : ''
    elseif menu.marked > 0
      menu.only_marked = !menu.only_marked
    else
      g:VimrcInfo('请先按 Ctrl-D 标记参数')
      return
    endif
    Update(id, menu, 1, row)
  elseif action ==# 'F4' || action ==# 'F5'
    var code = action ==# 'F5'
    if get(menu, 'multi', false) && (code ? has_key(menu, 'code') : menu.matches)
        && !empty(row) && Active(menu, id, row)
      try
        var error = Args.MultiSelect(menu, row, code)
        if empty(error)
          popup_close(id)
        elseif Current(menu)
          menu.blocked = error
          Notice(menu, id, error)
        else
          popup_close(id)
          g:VimrcWarn(error)
        endif
      catch
        popup_close(id)
        g:VimrcWarn(v:exception)
      endtry
    endif
  elseif index(['Ctrl-S', 'Ctrl-O', 'F2', 'F3'], action) >= 0
    if menu.args && menu.review && (action !=# 'F2' || has_key(menu, 'code'))
        && (action !=# 'F3' || menu.matches) && !empty(row) && Active(menu, id, row)
      var error = Args.SelectHunks(menu, action)
      if !empty(error)
        menu.blocked = error
        Notice(menu, id, error)
      else
        Update(id, menu, at, row)
      endif
    endif
  elseif action ==# 'F8'
    if menu.args && Active(menu, id, row)
      menu.guide = {name: '导出概览', saved: at, maxwidth: 68, toggle: "\<F8>", Clip: FitPath,
        hints: ['↑↓ 查看  F8/Esc 返回', 'Esc 返回', 'Esc'], rows: Args.ExportSummary(menu)}
      View.ShowGuide(menu, id, 1)
    endif
  elseif action ==# 'F6'
    if menu.args && !empty(menu.tree) && (menu.marked > 0 || !empty(row)) && Active(menu, id, row)
      Notice(menu, id, Args.FilterTree(menu))
    endif
  elseif action ==# 'Ctrl-Y'
    if menu.args && menu.local && Active(menu, id, row)
      Notice(menu, id, Args.CopyMarked(menu))
    endif
  elseif action ==# 'Ctrl-Q' || action ==# 'Ctrl-K'
    if menu.args && (menu.marked > 0 || !empty(row)) && Active(menu, id, row)
      var error = Args.Export(menu, id, row, action ==# 'Ctrl-K')
      if !empty(error)
        Notice(menu, id, error)
      endif
    endif
  elseif empty(row)
    return
  elseif action ==# 'Ctrl-L'
    Preview(menu, id, at)
  elseif action ==# 'Ctrl-B' || (menu.args && action ==# 'Ctrl-D')
    if menu.args
      var recorded = Args.Toggle(menu, row, action ==# 'Ctrl-B')
      Update(id, menu, at, menu.only_marked ? row : {})
      if !recorded
        Notice(menu, id, '已更改超过 8192 项，标记历史已清空')
      endif
    endif
  elseif action ==# 'Ctrl-D'
    # Only the keyboard can forget a record. The hint is not a button.
    filter(g:vimrc_closed_buffers, (_, entry) => entry.serial != row.serial)
    filter(menu.all, (_, entry) => entry.serial != row.serial)
    if empty(menu.all)
      popup_close(id)
    else
      Render(id, menu, at)
    endif
    redrawtabline
  else
    Visit(menu, id, row, get({'Ctrl-V': 'vsplit', 'Ctrl-X': 'split', 'Ctrl-T': 'tabedit'}, action, ''))
  endif
enddef

const ACTIONS = {"\<C-B>": 'Ctrl-B', "\<C-K>": 'Ctrl-K', "\<C-S>": 'Ctrl-S',
  "\<S-F2>": 'Shift-F2', "\<F14>": 'Shift-F2', "\<S-F3>": 'Shift-F3', "\<F15>": 'Shift-F3',
  "\<S-F6>": 'Shift-F6', "\<F18>": 'Shift-F6', "\<F7>": 'F7', "\<F8>": 'F8',
  "\<S-F9>": 'Shift-F9', "\<S-F10>": 'Shift-F10', "\<F21>": 'Shift-F9', "\<F22>": 'Shift-F10',
  "\<C-O>": 'Ctrl-O', "\<C-J>": 'Ctrl-J', "\<F2>": 'F2', "\<F3>": 'F3', "\<F4>": 'F4', "\<F5>": 'F5',
  "\<C-F>": 'Ctrl-F', "\<C-R>": 'Ctrl-R', "\<C-Y>": 'Ctrl-Y', "\<F6>": 'F6',
  "\<C-Q>": 'Ctrl-Q', "\<CR>": 'Enter', "\<kEnter>": 'Enter', "\<C-D>": 'Ctrl-D', "\<C-U>": '^U',
  "\<C-L>": 'Ctrl-L', "\<C-V>": 'Ctrl-V', "\<C-X>": 'Ctrl-X', "\<C-T>": 'Ctrl-T'}

def Handle(menu: dict<any>, id: number, event: string): bool
  if !Current(menu)
    popup_close(id)
    return true
  endif
  var selected = line('.', id)
  var key = View.GuideKey(menu, id, event, menu.help) ? '' : View.MenuKey(menu, id, event)
  if empty(key)
    # Both caret movement and menu navigation can replace the title.
    if menu.history_ui && !has_key(menu, 'guide') && !empty(popup_getpos(id))
        && (empty(menu.buttons) || selected != line('.', id))
      HistoryHeading(menu, line('.', id))
      popup_setoptions(id, {title: menu.toolbar})
    elseif !empty(menu.blocked) && !has_key(menu, 'guide') && !empty(popup_getpos(id))
      Notice(menu, id, menu.blocked)
    endif
    return true
  elseif key ==# "\<Esc>" && menu.more
    Activate(menu, id, 'back')
  elseif key ==# "\<Esc>" && !empty(menu.blocked)
    Update(id, menu, line('.', id))
  elseif key ==# "\<Esc>" && has_key(menu, 'code')
    Activate(menu, id, 'Ctrl-J')
  elseif key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif has_key(ACTIONS, key)
    Activate(menu, id, ACTIONS[key])
  elseif View.EditQuery(menu, key)
    menu.more = false
    Update(id, menu, 1)
  endif
  return true
enddef

def Show(menu: dict<any>, at: number)
  for row in menu.all
    row.folded = tolower(row.path)
  endfor
  menu.source = [win_getid(), bufnr(), b:changedtick]
  menu.prompt = '> '
  menu.history_ui = !menu.args && g:VimrcLocalTerminal() && exists('*g:VimrcFinderClicks') && g:VimrcFinderClicks()
  menu.more = false
  menu.blocked = ''
  menu.Activate = Activate
  menu.help = GUIDE
  menu.controls = [['Ctrl-L', ' 预览'], ['Enter', menu.args ? ' 打开' : ' 重开'], ['^U', ' 清空']]
  if menu.args
    menu.local = g:VimrcLocalTerminal()
    menu.review = menu.local && indexof(menu.all, (_, row) => has_key(row.pos, 'hunk')) >= 0
    menu.help = !menu.local ? Args.GUIDE : menu.review ? Args.REVIEW_GUIDE : Args.LOCAL_GUIDE
    menu.marked = 0
    menu.file = ''
    menu.only_marked = false
    menu.tree = Args.TreeTarget()
    if !empty(menu.tree)
      menu.help = ['F6     在文件树中筛选参数文件', '有标记时取全部标记，否则取筛选结果'] + menu.help
      add(menu.controls, ['F6', ' 文件树'])
    endif
    extend(menu.controls, [['Ctrl-Q', ' 导出'], ['Ctrl-K', ' 位置列表'], ['Ctrl-D', ' 标记'],
      ['Ctrl-Y', ' 复制'], ['F8', ' 概览']])
    if menu.review
      menu.review_controls = menu.controls + [['Ctrl-S', ' 选块'], ['Ctrl-O', ' 上下文']]
      menu.matches = indexof(menu.all, (_, row) => has_key(row.pos, 'match_length')) >= 0
      menu.multi = exists(':SimpleMultiReplace') == 2
      if menu.multi
        menu.help = Args.WORD_GUIDE + menu.help
      endif
      if menu.matches
        menu.help = Args.MATCH_GUIDE + menu.help
        add(menu.review_controls, ['F3', ' 标原匹配'])
        if menu.multi
          menu.help = Args.MULTI_GUIDE + menu.help
          add(menu.review_controls, ['F4', ' 直接多选'])
        endif
      endif
    endif
  endif
  var id = popup_menu([''], {filter: function(Handle, [menu]), mapping: false, drag: false, wrap: false})
  setwinvar(id, menu.flag, true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu, at)
enddef

def Navigate(step: number, count: number, group: bool)
  if !Editor()
    g:VimrcWarn('请在普通编辑窗切换参数')
    return
  endif
  try
    Args.Move(step, count, group)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Arguments(query: string)
  if !Editor()
    g:VimrcWarn('请在普通编辑窗查看参数列表')
  elseif argc() == 0
    g:VimrcInfo('当前窗口的参数列表为空')
  else
    var files = argv()
    Show({args: true, flag: 'jvide_arguments', all: Args.Rows(files), files: files,
      listid: arglistid(), cwd: getcwd(), query: query}, empty(query) ? argidx() + 1 : 1)
  endif
enddef

def Open()
  if !g:VimrcDirectTerminal() || !Editor()
    g:VimrcWarn('请在普通编辑窗查看最近关闭的文件')
    return
  elseif !g:VimrcCanReopenBuffer()
    g:VimrcInfo('还没有关闭的文件')
    return
  endif
  var loaded: dict<bool> = {}
  for info in getbufinfo({bufloaded: 1})
    loaded[info.name] = !!info.listed
  endfor
  Show({args: false, flag: 'vimrc_closed_files', query: '',
    all: mapnew(g:vimrc_closed_buffers, (_, entry) => Describe(entry, loaded))}, 1)
enddef

if g:VimrcDirectTerminal() && exists(':VimrcClosedFiles') != 2
  command VimrcClosedFiles call Open()
endif
if exists(':JVideArgs') != 2
  command -nargs=* JVideArgs call Arguments(<q-args>)
endif
for [suffix, step, key] in [['Next', '1', ']'], ['Prev', '-1', '[']]
  var command = 'JVideArg' .. suffix
  if exists(':' .. command) != 2
    execute 'command -bang -count=1 ' .. command .. ' call Navigate(' .. step .. ', <count>, <bang>0 ? true : false)'
    for [letter, bang] in [['a', ''], ['A', '!']]
      if empty(mapcheck(key .. letter, 'n'))
        execute 'nnoremap <silent> ' .. key .. letter .. ' <Cmd>execute v:count1 .. "' .. command .. bang .. '"<CR>'
      endif
    endfor
  endif
endfor
