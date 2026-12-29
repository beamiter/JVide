vim9script

import '../workbench/inspector_card.vim' as Card

export def Applies(context: any): bool
  return type(context) == v:t_dict && type(get(context, 'vimrc', 0)) == v:t_string
    && context.vimrc ==# 'terminal'
enddef

def Label(file: dict<any>, limit: number): string
  if strwidth(file.path) <= limit
    return file.path
  endif
  var name = join(file.parts[file.start :], '/')
  if strwidth(name) <= limit
    return name
  endif
  # Preserve the distinguishing directory and the filename ahead of
  # intermediate directories common to all the matches.
  var tail = file.parts[-1]
  var room = limit - strwidth(tail) - 1
  if room >= 2
    var parent = file.parts[file.start] .. (file.start < len(file.parts) - 2 ? '/…' : '')
    return Card.Clip(parent, room) .. '/' .. tail
  endif
  var head = strcharpart(name, 0, max([1, limit / 5]), true)
  return head .. Card.Clip(name, limit - strwidth(head), true)
enddef

# Keep a project-relative name when it fits. For longer paths, walk up
# from the basename only as far as needed to distinguish sibling results.
# Work once per buffer, even for a compiler reporting many hits in one file.
def Labels(rows: list<dict<any>>, root: string, limit: number): dict<string>
  var prefix = root ==# '/' ? root : root .. '/'
  var files: dict<dict<any>> = {}
  for row in rows
    if !row.valid || !row.bufnr || has_key(files, row.bufnr)
      continue
    endif
    var path = get(get(getbufinfo(row.bufnr), 0, {}), 'name', '')
    if stridx(path, prefix) == 0
      path = strpart(path, strlen(prefix))
    endif
    if !empty(path)
      # Preserve Vim's native path|location|message syntax highlighting.
      path = substitute(Card.Display(path), '\m|', '¦', 'g')
      var parts = split(path, '/')
      files[row.bufnr] = {path: path, parts: parts, start: len(parts)}
    endif
  endfor
  var pending = [values(files)]
  while !empty(pending)
    var groups: dict<list<dict<any>>> = {}
    for file in remove(pending, -1)
      if file.start == 0
        continue
      endif
      file.start -= 1
      var part = file.parts[file.start]
      if !has_key(groups, part)
        groups[part] = []
      endif
      add(groups[part], file)
    endfor
    extend(pending, filter(values(groups), (_, group) => len(group) > 1))
  endwhile

  var labels: dict<string> = {}
  var counts: dict<number> = {}
  for [buf, file] in items(files)
    var label = Label(file, limit)
    labels[buf] = label
    counts[label] = get(counts, label, 0) + 1
  endfor
  # An abbreviated directory or filename can introduce a fresh collision.
  for [buf, label] in items(labels)
    if counts[label] > 1
      var tag = '#' .. buf .. ' '
      labels[buf] = tag .. Card.Clip(label, limit - strlen(tag), true)
    endif
  endfor
  return labels
enddef

# Vim calls this when filling the list buffer, including on history changes.
# Read its current ID and rows instead of capturing an import snapshot.
export def Render(info: dict<any>): list<string>
  var fields = {id: info.id, items: 0, context: 0, winid: 0}
  var data = info.quickfix ? getqflist(fields) : getloclist(info.winid, fields)
  if !Applies(get(data, 'context', {}))
    return []
  endif
  var root = get(data.context, 'root', '')
  var win = get(getwininfo(data.winid), 0, {})
  var width = get(win, 'width', &columns) - get(win, 'textoff', 0)
  # On the first fill Vim measures the number column on the empty buffer.
  if !empty(win) && getwinvar(data.winid, '&number')
    width -= max([0, strlen(string(len(data.items))) + 1 - getwinvar(data.winid, '&numberwidth')])
  endif
  width = max([1, width])
  var limit = max([5, min([48, (width - 6) / 2])])
  var labels = Labels(data.items, type(root) == v:t_string ? root : '', limit)
  var pad = width >= 48 ? max(mapnew(values(labels), (_, name) => strwidth(name))) : 0
  var lines: list<string> = []
  for row in data.items[info.start_idx - 1 : info.end_idx - 1]
    if !row.valid || !has_key(labels, row.bufnr) || row.lnum <= 0
      add(lines, '')
      continue
    endif
    var kind = index(['E', 'W', 'I'], row.type) < 0 ? ' ' : row.type
    var position = string(row.lnum) .. (row.col > 0 ? ':' .. row.col : '')
    var label = labels[row.bufnr]
    var prefix = printf('%s %-*S|%s| ', kind, pad, label, position)
    var room = width - strwidth(prefix)
    if room < 1
      add(lines, Card.Clip(kind .. ' ' .. position .. ' ' .. label, width))
      continue
    endif
    var message = row.text
    if kind !=# ' '
      message = substitute(message, '\m\c^\%(error\|warning\|warn\|info\|note\)\%(:\s\+\ze\S\|\ze\[E\d\+\]\)', '', '')
    endif
    var shown = Card.Display(strcharpart(message, 0, room + 1, true))
    add(lines, prefix .. Card.Clip(shown, room))
  endfor
  return lines
enddef
