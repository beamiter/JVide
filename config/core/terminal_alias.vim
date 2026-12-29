vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

def Draw(menu: dict<any>, id: number, _: number = 0)
  var width = min([46, &columns - 6])
  if width < 14 || &lines < 7
    popup_close(id)
    return
  endif
  if View.ShowGuide(menu, id, 1)
    return
  endif
  var title = View.MenuTitle(menu, '会话 #' .. menu.terminal, width, '', [], '@')
  var note = empty(menu.error)
    ? (width >= 40 ? '英文开头，可用数字、_ 和 -，最多 32 位' : '英文开头，最多 32 位')
    : menu.error
  var save = empty(menu.query) && menu.named ? '[移除]' : '[保存]'
  var buttons = save .. '  [取消]'
  menu.row_buttons = {2: [0, strwidth(buttons)]}
  menu.pressed = ''
  View.MenuFrame(id, width, 2, 2, false, false, title)
  var actions = View.Line(buttons)
  View.Mark(actions, 'Title', 1, strlen(save))
  popup_settext(id, [View.Line(Card.Clip(note, width), empty(menu.error) ? 'LineNr' : 'WarningMsg'), actions])
enddef

def Save(menu: dict<any>, id: number)
  var alias = empty(menu.query) ? '' : '@' .. menu.query
  menu.error = menu.Commit(alias)
  if empty(menu.error)
    popup_close(id)
  else
    Draw(menu, id)
  endif
enddef

def Click(menu: dict<any>, id: number, _: number)
  var cell = getmousepos().screencol - popup_getpos(id).core_col
  if cell < strwidth('[保存]')
    Save(menu, id)
  elseif cell >= strwidth('[保存]  ')
    popup_close(id)
  endif
enddef

def Handle(menu: dict<any>, id: number, key: string): bool
  if !View.GuideKey(menu, id, key, ['Enter  保存', 'Esc    取消'])
    if key ==# "\<Esc>" || key ==# "\<C-C>"
      popup_close(id)
    elseif key ==# "\<CR>" || key ==# "\<kEnter>"
      Save(menu, id)
    elseif key ==# '@' && menu.caret == 0
      # The permanent prefix already supplies the @ in a typed alias.
      return true
    elseif View.EditQuery(menu, key)
      menu.error = ''
      Draw(menu, id)
    endif
  endif
  return true
enddef

def g:JVideTerminalAlias(item: dict<any>, Commit: func)
  var menu: dict<any> = {query: strpart(item.alias, 1), named: !empty(item.alias),
    terminal: item.terminal, error: '', Commit: Commit, RowAction: Click}
  var id = popup_create([''], {border: [], zindex: 200, mapping: false, wrap: false,
    drag: false, scrollbar: false, highlight: 'Pmenu', filter: function(Handle, [menu])})
  View.SetupMenu(id, menu, function(Draw, [menu, id]), true)
  Draw(menu, id)
enddef
