vim9script

# Only lives while input() owns the command line. The buffer, its properties
# and its undo history remain untouched until the user confirms the edit.
var prompt: dict<any> = {}
var popup = 0

def Close()
  if popup > 0
    popup_close(popup)
    popup = 0
  endif
enddef

def Snippet(text: string, col: number, width: number): string
  # Center the excerpt around the first edit even on a minified line. Limit
  # the substring before translating tabs and controls for the terminal.
  var char = col > strlen(text) ? strchars(text, true) : charidx(text, col - 1)
  var start = max([0, char - width / 4])
  var left = start > 0 ? '…' : ''
  var part = strcharpart(text, start, width + 1, true)
  var result = left
  var cells = strdisplaywidth(left)
  for c in split(part, '\zs')
    var safe = c ==# "\t" ? '  ' : strtrans(c)
    cells += strdisplaywidth(safe)
    if cells >= width
      return result .. '…'
    endif
    result ..= safe
  endfor
  return result
enddef

def Draw()
  if empty(prompt) || getcmdtype() !=# '@' || getcmdline() ==# ''
      || bufnr() != prompt.buf || win_getid() != prompt.win
      || b:changedtick != prompt.tick || !&l:modifiable || &l:readonly
      || get(b:, 'simplemulti_state', {}) isnot prompt.state
      || prompt.state.items != prompt.items || &columns < 32 || &lines < 10
    Close()
    return
  endif
  var rows = prompt.kind ==# 'template'
    ? prompt.Plan(prompt.sample, getcmdline(), prompt.sources, {}, prompt.cache)
    : prompt.Plan(prompt.sample, prompt.kind, [getcmdline()], prompt.sources)
  if empty(rows)
    Close()
    return
  endif
  var width = min([&columns - 6, 100])
  var lines: list<string> = []
  for row in rows
    var prefix = printf('%d ', row.lnum)
    var limit = width - strlen(prefix) - 2
    add(lines, prefix .. '- ' .. Snippet(row.before, row.col, limit))
    add(lines, prefix .. '+ ' .. Snippet(row.after, row.col, limit))
  endfor
  if popup == 0
    popup = popup_create(lines, {
      pos: 'botleft', line: &lines - &cmdheight - 1, col: (&columns - width) / 2,
      wrap: false, border: [], padding: [0, 1, 0, 1], mapping: false,
      minwidth: width, maxwidth: width, scrollbar: false, zindex: 150,
      title: printf(' %s · %d selected ', prompt.kind, len(prompt.items)),
    })
    setwinvar(popup, 'simplemulti_preview', true)
    matchadd('DiffDelete', '^\d\+ - .*', 10, -1, {window: popup})
    matchadd('DiffAdd', '^\d\+ + .*', 10, -1, {window: popup})
  else
    popup_settext(popup, lines)
  endif
enddef

export def Update()
  var was_open = popup > 0
  try
    Draw()
  catch
    # A missing highlight group or a closed popup must not break input().
    Close()
  endtry
  # input() redraws the command line alone. A populated, "visible" popup
  # can otherwise remain absent from the terminal until input() returns.
  if was_open || popup > 0
    redraw
  endif
enddef

export def Prompt(kind: string, state: dict<any>, items: list<dict<any>>, Plan: func): string
  var label = $'SimpleMulti {kind}: '
  if kind ==# 'template'
    label = &columns >= 120
      ? 'Template {n:3} {text} {line} {col} {i} {row} {field:1} {occurrence} {count}: '
      : &columns >= 96 ? 'Template {n:3} {text} {line} {col} {i} {row} {field:1}: '
      : &columns >= 80 ? 'Template {n:3} {text} {line} {col} {i}: '
      : 'Template {n:3} {text}: '
  endif
  var configured: any = get(g:, 'simplemulti_preview_lines', 4)
  var limit = min([(&lines - &cmdheight - 4) / 2, 12,
    type(configured) == v:t_number ? configured : 4])
  if !has('popupwin') || limit < 1 || !empty(prompt)
    return input(label)
  endif
  # Save the sampled lines once per prompt. Keep every edit on each line
  # and enough context for Snippet() even at maximum popup width. Cropping
  # distant text here avoids walking a long UTF-8 prefix on every key.
  var sample: list<dict<any>> = []
  var sources: dict<string> = {}
  var remaining = 1024 * 1024
  var ordered = sort(copy(items), (a, b) => a.lnum == b.lnum ? a.col - b.col : a.lnum - b.lnum)
  var i = 0
  while i < len(ordered) && limit > 0
    var first = ordered[i]
    var text = getline(first.lnum)
    var base = 0
    if first.col > 8193
      # Count back from the selection in a bounded window. Discard its
      # potentially partial first character and keep composing marks with
      # their base. If there is too little context, keep the full prefix.
      var start = first.col - 1 - 8192
      var left = strpart(text, start, 8192)
      var count = strchars(left, true)
      if count > 128
        base = start + byteidx(left, count - 128)
        text = strpart(text, base)
      endif
    endif
    while i < len(ordered) && ordered[i].lnum == first.lnum
      var item = ordered[i]
      # Plan edits the excerpt at col. Template {col} still refers to
      # the original byte column, even after a long prefix was dropped.
      add(sample, base == 0 ? item : {lnum: item.lnum, col: item.col - base,
        source_col: item.col, length: item.length})
      i += 1
    endwhile
    var last = sample[-1]
    var endcol = last.col - 1 + last.length
    if strlen(text) - endcol > 8192
      text = strpart(text, 0, endcol) .. strcharpart(strpart(text, endcol), 0, 128, true)
    endif
    remaining -= strlen(text)
    if remaining < 0
      return input(label)
    endif
    sources[first.lnum] = text
    limit -= 1
  endwhile
  prompt = {buf: bufnr(), win: win_getid(), tick: b:changedtick,
    state: state, kind: kind, items: items, sample: sample, sources: sources,
    cache: {all: ordered, sample: {}}, Plan: Plan}
  var answer = ""
  try
    augroup SimpleMultiPreview
      autocmd!
      autocmd CmdlineChanged * simplemulti#preview#Update()
    augroup END
    answer = input(label)
  finally
    autocmd! SimpleMultiPreview
    prompt = {}
    Close()
  endtry
  return answer
enddef
