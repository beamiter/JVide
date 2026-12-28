vim9script

import autoload 'simplemulti/spacing.vim' as Spacing

var s_applying = false
var s_paste_id = 0

# One cached Occurrences() answer, keyed on the buffer, the word, the text and
# 'iskeyword'.  The last one matters even when the word under the cursor does
# not change: adding `-` can turn `font` in `font-size` from an occurrence into
# a word fragment without moving b:changedtick.
# SelectNext() used to rescan the whole buffer on every press -- 11.7 ms per
# <C-n> on a 20000-line buffer holding three occurrences of the word, paid in
# full again on the press that finds nothing left to select.  Now the first
# press pays it and the rest cost 0.05 ms.  The answer only moves
# when one of those three key parts moves, and painting the selections does not
# move any of them: prop_add() and prop_remove() leave b:changedtick alone
# (measured), so the entry survives the Refresh() that every press triggers.
# One entry is enough because a multi-cursor session works on one word at a
# time, and keying on bufnr() means switching buffers cannot serve a stale list.
var s_cache: dict<any> = {}

# Selection changes have no text undo entries. Each transition owns one
# slot: before the current position it holds an undo snapshot, after it
# a redo snapshot. Both directions share the same per-buffer limit.
var s_history: dict<dict<any>> = {}
const HISTORY_LIMIT = 32

# One post-edit set per buffer. Keep only byte ranges, never the original
# or replacement strings. A new edit invalidates these independently of
# the selection history.
var s_results: dict<dict<any>> = {}

# `keys` is the Key() set of `items`, carried alongside so that AddItem() can
# reject a duplicate with a hash lookup.  It used to rebuild the whole key list
# with index(mapnew(...)) on every add, which made a run of selections
# quadratic: 400 <C-Down> presses cost 163 ms, and cost 70 ms once the set
# replaced the rebuild.  `painted` is the [first, last] line range the previous
# Refresh() actually put properties on, so the next one can sweep that range
# instead of the whole buffer, and `painted_tick` is the b:changedtick that
# range was recorded at -- the narrowing is only sound while the text has not
# moved underneath it.  It starts at -1, which no b:changedtick can equal, so
# the first Refresh() of every state sweeps the whole buffer once.
def EmptyState(): dict<any>
  return {items: [], keys: {}, painted: [0, 0], painted_tick: -1,
    kind: 'word', word: '', primary: -1, changedtick: b:changedtick}
enddef

def State(): dict<any>
  # A b:simplemulti_state left behind by an older copy of this file -- the
  # buffer-local survives re-sourcing the plugin mid-session -- has no `keys`,
  # no `painted` and no `painted_tick`, and every access to them would throw
  # E716.  Treat a dict of the wrong shape the same as no dict at all.
  if !exists('b:simplemulti_state') || type(b:simplemulti_state) != v:t_dict
      || type(get(b:simplemulti_state, 'items', 0)) != v:t_list
      || type(get(b:simplemulti_state, 'keys', 0)) != v:t_dict
      || type(get(b:simplemulti_state, 'painted', 0)) != v:t_list
      || len(get(b:simplemulti_state, 'painted', [])) != 2
      || type(b:simplemulti_state.painted[0]) != v:t_number
      || type(b:simplemulti_state.painted[1]) != v:t_number
      || type(get(b:simplemulti_state, 'painted_tick', '')) != v:t_number
      || type(get(b:simplemulti_state, 'changedtick', '')) != v:t_number
      || type(get(b:simplemulti_state, 'primary', '')) != v:t_number
      || type(get(b:simplemulti_state, 'kind', 0)) != v:t_string
      || type(get(b:simplemulti_state, 'word', 0)) != v:t_string
    b:simplemulti_state = EmptyState()
  endif
  return b:simplemulti_state
enddef

# TextChanged normally clears a live selection through Invalidate(), but public
# functions can be called from another autocmd or Vim9 function before that
# event is delivered.  Never apply byte ranges recorded against older text.
def ActionState(): dict<any>
  var state = State()
  if !s_applying && !empty(state.items) && state.changedtick != b:changedtick
    Clear()
    return State()
  endif
  return state
enddef

export def SetupHighlights()
  highlight default SimpleMultiSelection cterm=reverse gui=reverse
  highlight default SimpleMultiPrimary cterm=bold,reverse gui=bold,reverse
enddef

export def Setup()
  SetupHighlights()
  # A native frame chooses the highest-priority text property at each
  # glyph. Selections must win over syntax and semantic tokens.
  if empty(prop_type_get('SimpleMultiSelection'))
    prop_type_add('SimpleMultiSelection', {highlight: 'SimpleMultiSelection', combine: true, priority: 120, override: true})
  endif
  if empty(prop_type_get('SimpleMultiPrimary'))
    prop_type_add('SimpleMultiPrimary', {highlight: 'SimpleMultiPrimary', combine: true, priority: 120, override: true})
  endif
enddef

def Key(item: dict<any>): string
  return $'{item.lnum}:{item.col}'
enddef

# Cheap read-only views for statuslines and minimaps. Do not initialize a
# session on a redraw, copy the range list for a count, or expose stale bytes.
def LiveState(buf: number): dict<any>
  var state: any = getbufvar(buf, 'simplemulti_state', {})
  if type(state) != v:t_dict || type(get(state, 'items', 0)) != v:t_list
      || type(get(state, 'kind', 0)) != v:t_string
      || type(get(state, 'primary', '')) != v:t_number
      || state.primary < 0 || state.primary >= len(state.items)
      || empty(state.items) || get(state, 'changedtick', -1) != getbufvar(buf, 'changedtick', -2)
    return {}
  endif
  return state
enddef

export def Summary(buf: number = 0): dict<any>
  var state = LiveState(buf == 0 ? bufnr() : buf)
  return empty(state) ? {} : {count: len(state.items), primary: state.primary + 1,
    kind: state.kind}
enddef

export def SelectionLines(buf: number = 0): list<number>
  var state = LiveState(buf == 0 ? bufnr() : buf)
  return empty(state) ? [] : uniq(sort(mapnew(state.items, (_, item) => item.lnum), 'n'))
enddef

# Synchronous row-only operations (move/copy) can keep every byte span
# and insertion cursor, provided the destination lines are unchanged.
# Check the complete mapping before repainting any part of the session.
export def EditLines(ShiftRows: func(list<number>): list<number>): bool
  var origin = bufnr()
  var window = win_getid()
  var state = LiveState(origin)
  if empty(state) || !&l:modifiable || &l:readonly || len(state.items) > MaximumSelections()
    return false
  endif
  var revision = get(b:, 'simplemulti_revision', 0)
  var rows = SelectionLines()
  var before = mapnew(rows, (_, row) => getline(row))
  try
    var moved = ShiftRows(copy(rows))
    if bufnr() != origin || win_getid() != window || b:changedtick == state.changedtick
        || revision != get(b:, 'simplemulti_revision', 0) || len(moved) != len(rows)
      return false
    endif
    var positions: dict<number> = {}
    var last = 0
    for i in range(len(rows))
      if moved[i] <= last || moved[i] > line('$') || getline(moved[i]) !=# before[i]
        return false
      endif
      positions[rows[i]] = moved[i]
      last = moved[i]
    endfor
    var items = mapnew(state.items, (_, item) => extendnew(item, {lnum: positions[item.lnum]}))
    var updated = EmptyState()
    updated.kind = state.kind ==# 'vertical' ? 'vertical' : 'ranges'
    if updated.kind ==# 'ranges'
      # Freeze the new selection so :SimpleMultiAll won't add originals
      # back after duplicating only a subset of the matches.
      updated.ranges = FileOrder(items)
    endif
    ForgetHistory(origin)
    b:simplemulti_state = updated
    var primary = items[state.primary]
    cursor(primary.lnum, primary.col)
    ReplaceSelections(updated, items, state.primary)
  finally
    if bufnr() == origin && b:changedtick != state.changedtick && State() is state
      Invalidate()
    endif
  endtry
  return true
enddef

# Position-based navigation needs the actual spans, but must never edit our
# live objects. A selection can change without b:changedtick moving at all.
export def SelectionSnapshot(buf: number = 0): dict<any>
  var source = buf == 0 ? bufnr() : buf
  var state = LiveState(source)
  return empty(state) ? {} : {revision: getbufvar(source, 'simplemulti_revision', 0),
    items: deepcopy(FileOrder(state.items))}
enddef

def Changed()
  s_paste_id += 1
  b:simplemulti_revision = get(b:, 'simplemulti_revision', 0) + 1
  if exists('#User#SimpleMultiChanged')
    try
      doautocmd <nomodeline> User SimpleMultiChanged
    catch
      # Observers must not interrupt an edit or keep stale selections alive.
    endtry
  endif
  redrawstatus
enddef

def Refresh()
  Setup()
  var state = State()
  # The two sweeps used to run over 1 to line('$') on every press.  That is
  # cheap while the buffer is small and stops being cheap when it is not: with
  # 1000 selections live the pair costs 0.037 ms at 2000 lines, 0.237 ms at
  # 20000, and 1.595 ms at 100000 -- by then three quarters of everything
  # Refresh() does.  Properties of ours can only exist where the previous
  # Refresh() put them, so sweeping that range (widened to cover the lines this
  # call is about to paint, in case a caller reordered items into it) removes
  # exactly the same properties for 0.001 ms.  Clear() keeps the whole-buffer
  # sweep as the backstop for anything that escapes this bookkeeping.
  var sweep_first: number = state.painted[0]
  var sweep_last: number = state.painted[1]
  if state.painted_tick != b:changedtick
    # ...but "properties of ours can only exist where the previous Refresh()
    # put them" stops being true the moment the text moves, because Vim keeps
    # text properties in the undo state.  Invalidate() normally removes an
    # undo-restored property as soon as TextChanged is delivered, but this is
    # the backstop for a suppressed event and for re-sourcing mid-session: the
    # fresh state has no memory of what the previous one painted.  The first
    # Refresh() after any text change therefore sweeps everything; later
    # presses, which cannot change text, narrow again.
    sweep_first = 1
    sweep_last = line('$')
  endif
  for item in state.items
    if sweep_first == 0 || item.lnum < sweep_first
      sweep_first = item.lnum
    endif
    if item.lnum > sweep_last
      sweep_last = item.lnum
    endif
  endfor
  if sweep_first > 0
    sweep_last = min([sweep_last, line('$')])
    if sweep_first <= sweep_last
      prop_remove({type: 'SimpleMultiSelection', all: true}, sweep_first, sweep_last)
      prop_remove({type: 'SimpleMultiPrimary', all: true}, sweep_first, sweep_last)
    endif
  endif
  var painted_first = 0
  var painted_last = 0
  for index in range(len(state.items))
    var item = state.items[index]
    var length = item.length
    if length <= 0
      # A Vertical() cursor carries no length; give it one column to show, and
      # nothing at all when it sits past the end of its line.  getline() is
      # only needed for those, so it stays out of the common path where every
      # item already knows how wide it is.
      length = strlen(matchstr(getline(item.lnum), '.', item.col - 1))
    endif
    if length <= 0
      continue
    endif
    prop_add(item.lnum, item.col, {
      type: index == state.primary ? 'SimpleMultiPrimary' : 'SimpleMultiSelection',
      length: length,
    })
    if painted_first == 0 || item.lnum < painted_first
      painted_first = item.lnum
    endif
    if item.lnum > painted_last
      painted_last = item.lnum
    endif
  endfor
  state.painted = [painted_first, painted_last]
  state.painted_tick = b:changedtick
  Changed()
  redraw
enddef

# The one pattern both WordAtCursor() and Occurrences() search with, so that
# the word the cursor is on is by construction a word the scan can find.
def WordPattern(word: string): string
  return '\C\V\<' .. escape(word, '\') .. '\>'
enddef

# Providers can check the effective selection limit before switching buffers.
export def MaximumSelections(): number
  # This value sits in a loop boundary and in the cache key.  A typo in a vimrc
  # must not turn `0` into the surprising cap of one (the first hit made
  # len(out) >= 0), or make a comparison throw halfway through a keypress.
  var configured: any = get(g:, 'simplemulti_max_selections', 1000)
  return type(configured) == v:t_number && configured > 0 ? configured : 1000
enddef

def ForgetHistory(buf: number)
  if has_key(s_history, buf)
    remove(s_history, buf)
  endif
enddef

export def ForgetResult(buf: number)
  if has_key(s_results, buf)
    remove(s_results, buf)
  endif
enddef

# Workbench/status queries must not create a session or scan the text.
export def CanReselect(): bool
  var buf = bufnr()
  var result = get(s_results, buf, {})
  return !empty(result) && !s_applying && &l:modifiable && !&l:readonly
    && result.tick == b:changedtick && result.encoding ==# &encoding
    && len(result.items) <= MaximumSelections()
    && empty(LiveState(buf)) && result.file ==# expand('%:p')
enddef

export def Reselect(): bool
  if !CanReselect()
    return false
  endif
  var result = s_results[bufnr()]
  # The live session is buffer-local and can be inspected by other plugins.
  # Keep the private snapshot independent for a later Clear and Reselect.
  return ActivateRanges(deepcopy(result.items), result.items[result.primary])
enddef

def SelectionEntry(): dict<any>
  var state = LiveState(bufnr())
  # Item dictionaries and provider ranges are immutable. Only the list
  # of active items changes in place. Rebuild the key set on restore.
  var entry = empty(state) ? EmptyState() : copy(state)
  entry.items = copy(entry.items)
  entry.keys = {}
  entry.cursor = getcurpos()
  return entry
enddef

def Remember()
  var buf = bufnr()
  var history = get(s_history, buf, {})
  if empty(history) || history.tick != b:changedtick
    history = {tick: b:changedtick, steps: [], position: 0}
    s_history[buf] = history
  elseif history.position < len(history.steps)
    # Only a new selection change starts a branch. Moving the primary
    # selection or restoring a saved step never comes through here.
    remove(history.steps, history.position, -1)
  endif
  add(history.steps, SelectionEntry())
  if len(history.steps) > HISTORY_LIMIT
    remove(history.steps, 0)
  endif
  history.position = len(history.steps)
enddef

def CanReplay(buf: number, redo: bool): bool
  var source = buf == 0 ? bufnr() : buf
  var history = get(s_history, source, {})
  if empty(history) || history.tick != getbufvar(source, 'changedtick', -1)
    return false
  endif
  var at = history.position - (redo ? 0 : 1)
  return at >= 0 && at < len(history.steps) && len(history.steps[at].items) <= MaximumSelections()
enddef

export def CanUndoSelection(buf: number = 0): bool
  return CanReplay(buf, false)
enddef

export def CanRedoSelection(buf: number = 0): bool
  return CanReplay(buf, true)
enddef

def ReplaySelection(redo: bool): bool
  if !CanReplay(0, redo)
    return false
  endif
  # Swap in the state we are leaving, including any intervening focus
  # changes. Publish the new position before Refresh() notifies observers.
  var history = s_history[bufnr()]
  var at = history.position - (redo ? 0 : 1)
  var entry = history.steps[at]
  history.steps[at] = SelectionEntry()
  history.position += redo ? 1 : -1
  setpos('.', remove(entry, 'cursor'))
  # Sweep the current paint, including items that we are about to drop.
  var state = State()
  entry.painted = state.painted
  entry.painted_tick = state.painted_tick
  for item in entry.items
    entry.keys[Key(item)] = true
  endfor
  b:simplemulti_state = entry
  Refresh()
  return true
enddef

export def UndoSelection(): bool
  return ReplaySelection(false)
enddef

export def RedoSelection(): bool
  return ReplaySelection(true)
enddef

# This used to walk the line run by run from column 1 -- match(text, '\k\+',
# start), matchstr() the run back out, advance, repeat -- which rescans the
# string from each offset and is quadratic in line length.  One <C-n> with the
# cursor near the end of a minified .js/.css/.json line cost 34 ms at 43 KB,
# 287 ms at 175 KB and 1087 ms at 351 KB: a full second of frozen Vim for a
# keypress.  expand('<cword>') answers the same question in 0.0001 ms no matter
# how long the line is, and one matchstrpos() anchored near the cursor recovers
# the start column in 0.012 ms, flat -- 35 ms for the whole press at 351 KB,
# the rest of which is Occurrences() walking that one enormous line.
#
# Taking the word from <cword> rather than from \k\+ also settles a
# disagreement that mattered on multibyte text.  \k\+ treats a run of keyword
# characters as one word whatever scripts they mix; <cword> and the \< \> atoms
# both split it where mb_get_class() changes.  So with the cursor on `name`
# inside `変数name` the old scan called the word `変数name`, and Occurrences()
# then hunted for \<変数name\> -- never the \<name\> the user was pointing at,
# and never the standalone `name` elsewhere in the buffer.  Now both ends agree,
# because the anchor below searches with the very pattern Occurrences() uses.
def WordAtCursor(): dict<any>
  var word = expand('<cword>')
  # <cword> falls forward to the next word on the line when the cursor sits on
  # whitespace, and hands back a run of punctuation when it sits on
  # punctuation.  The second is not a word at all; the first is a word, but not
  # this one, and the span check below is what rejects it.
  if empty(word) || word !~# '^\k\+$'
    return {}
  endif
  var cursor_col = col('.')
  # An occurrence covering the cursor cannot begin earlier than
  # cursor_col - strlen(word), and two occurrences of the same word cannot
  # overlap, so the first match at or after that probe is the one under the
  # cursor.  The probe deliberately starts short of the word and so can land
  # inside whatever precedes it, which is why the fourth argument is here:
  # given a {start} but no {count}, match() searches a copy of the string
  # truncated at {start}, and \< then fires on the truncated head --
  # match('abcdef', '\<def\>', 3) claims a word boundary in the middle of
  # `abcdef` where match('abcdef', '\<def\>', 3, 1) correctly finds none.  The
  # two agree at every probe this actually produces (5021 cursor positions over
  # a mixed-script corpus, no disagreement), so the {count} is not covering for
  # a live bug -- it is what makes the anchor correct on its own terms instead
  # of by an accident of the arithmetic above it.
  var hit = matchstrpos(getline('.'), WordPattern(word),
    max([0, cursor_col - strlen(word)]), 1)
  if hit[1] < 0 || cursor_col < hit[1] + 1 || cursor_col > hit[2]
    return {}
  endif
  return {word: word, lnum: line('.'), col: hit[1] + 1, length: strlen(word)}
enddef

# matchbufline() runs the scan in Vim, but materializes every match. Limit
# it to whole lines with a known byte budget. Long lines and the two partial
# lines on either side of a wrapped search keep the bounded per-hit walk.
# An empty needle means a user pattern. Collect one extra hit to distinguish a
# complete selection from a capped page, and refuse empty matches.
def ScanOccurrences(pattern: string, needle: string, maximum: number,
    first: list<number>, last: list<number>): list<dict<any>>
  var out: list<dict<any>> = []
  var width = strlen(needle)
  var lnum = first[0]
  var full_end = last[0] - (last[1] >= 0 ? 1 : 0)
  var hit_limit = width == 0 && maximum < v:numbermax ? maximum + 1 : maximum
  var byte_limit = min([65536, max([4096, width * min([maximum, 1000])])])
  var end_byte = full_end >= lnum && exists('*matchbufline') && has('byte_offset')
    ? line2byte(full_end + 1) : -1
  while lnum <= last[0]
    var start = lnum == first[0] ? first[1] : 0
    if start == 0 && end_byte > 0 && lnum <= full_end
      var offset = line2byte(lnum)
      var finish = offset + byte_limit >= end_byte ? full_end : byte2line(offset + byte_limit) - 1
      # For a long line, an exact string count bounds the number of literal
      # or whole-word hits without allocating a list of them. A sparse line
      # can then be matched in one pass instead of copied per occurrence.
      if finish < lnum && width > 0 && count(getline(lnum), needle) <= min([maximum, 1000])
        finish = lnum
      endif
      if offset > 0 && finish >= lnum
        for hit in matchbufline(bufnr(), pattern, lnum, finish)
          var length = width > 0 ? width : strlen(hit.text)
          if length <= 0
            throw 'SimpleMulti: empty or overlapping match'
          endif
          add(out, {lnum: hit.lnum, col: hit.byteidx + 1, length: length})
          if len(out) >= hit_limit
            return out
          endif
        endfor
        lnum = finish + 1
        continue
      endif
    endif
    var text = getline(lnum)
    var stop = lnum == last[0] && last[1] >= 0 ? last[1] : strlen(text)
    # match() copies a Vim9 string argument on each hit. Bound those
    # copies on dense, minified ASCII lines. One byte of context on each
    # side is sufficient for ASCII word boundaries, even at a wrap point.
    # Keep the full context for Unicode, long needles and general patterns.
    var chunked = width > 0 && width <= 4096 && stop - start > 65536
      && strlen(text) == strchars(text)
    var chunk = ''
    var base = 0
    var limit = 0
    while start < stop || (width == 0 && start == stop)
      # Keep the context before a nonzero start so a word boundary isn't
      # manufactured by truncating the line at the cursor.
      var found: number
      var length = width
      if chunked
        if start >= limit
          base = max([0, start - 1])
          limit = min([stop, start + 4096])
          chunk = strpart(text, base, limit - base + width)
        endif
        found = match(chunk, pattern, start - base, 1)
        if found < 0 || base + found >= limit
          start = limit
          continue
        endif
        found += base
      elseif width > 0
        found = match(text, pattern, start, 1)
      else
        var hit = matchstrpos(text, pattern, start, 1)
        found = hit[1]
        length = hit[2] - hit[1]
      endif
      if found < 0 || found + length > stop
        break
      endif
      if length <= 0 || found < start
        throw 'SimpleMulti: empty or overlapping match'
      endif
      add(out, {lnum: lnum, col: found + 1, length: length})
      if len(out) >= hit_limit
        return out
      endif
      start = found + length
    endwhile
    lnum += 1
  endwhile
  return out
enddef

def Occurrences(word: string, maximum: number, first: list<number>, literal: bool): list<dict<any>>
  if empty(word)
    return []
  endif
  var pattern = literal ? '\C\V' .. escape(word, '\') : WordPattern(word)
  var tail = ScanOccurrences(pattern, word, maximum, first, [line('$'), -1])
  if len(tail) == maximum || first == [1, 0]
    return tail
  endif
  # The wrapped prefix is exclusive of the seed, even within the same line.
  # Keep the result in buffer order so SelectNext's walk after the primary
  # works independently of which side of the wrap it is on.
  var head = ScanOccurrences(pattern, word, maximum - len(tail), [1, 0], first)
  return extend(head, tail)
enddef

def CachedOccurrences(word: string, first: list<number> = [1, 0],
    literal: bool = false): list<dict<any>>
  # The cap and scan origin belong in the key as much as the buffer, word and
  # text do. SelectAll scans from line one; a running SelectNext session
  # starts where its first accepted occurrence was, then wraps only at EOF.
  var maximum = MaximumSelections()
  if get(s_cache, 'bufnr', -1) == bufnr()
      && get(s_cache, 'word', '') ==# word
      && get(s_cache, 'literal', false) == literal
      && get(s_cache, 'changedtick', -1) == b:changedtick
      && get(s_cache, 'iskeyword', '') ==# &l:iskeyword
      && get(s_cache, 'maximum', -1) == maximum
      && get(s_cache, 'first', []) == first
    return s_cache.items
  endif
  var items = Occurrences(word, maximum, first, literal)
  s_cache = {bufnr: bufnr(), word: word, changedtick: b:changedtick,
    iskeyword: &l:iskeyword, maximum: maximum, first: first, literal: literal, items: items}
  return items
enddef

def AddItem(state: dict<any>, item: dict<any>): bool
  var key = Key(item)
  if has_key(state.keys, key) || len(state.items) >= MaximumSelections()
    return false
  endif
  add(state.items, item)
  if item.length == 0 && state.kind !=# 'vertical'
    state.mixed = true
  endif
  state.keys[key] = true
  state.primary = len(state.items) - 1
  state.changedtick = b:changedtick
  cursor(item.lnum, item.col)
  return true
enddef

# Cached matches are in file order. Start at the primary using a binary
# search, so a counted gesture need not rescan every earlier hit for each
# addition. Comparing dicts with index() here was particularly expensive.
def LowerBound(items: list<dict<any>>, primary: dict<any>): number
  var lo = 0
  var hi = len(items)
  while lo < hi
    var mid = (lo + hi) / 2
    if ComparePosition(items[mid], primary) < 0
      lo = mid + 1
    else
      hi = mid
    endif
  endwhile
  return lo
enddef

def NextCandidate(state: dict<any>, occurrences: list<dict<any>>, start: number): dict<any>
  var i = start
  var remaining = len(occurrences)
  while remaining > 0
    if i == len(occurrences)
      i = 0
    endif
    var item = occurrences[i]
    i += 1
    remaining -= 1
    if has_key(state.keys, Key(item))
      continue
    endif
    # A vertically added insertion point can sit inside a word that the
    # next wrapped scan would otherwise select. Keep the edit plan disjoint.
    if get(state, 'mixed', false) && indexof(state.items, (_, point) =>
        point.length == 0 && point.lnum == item.lnum && point.col > item.col
        && point.col < item.col + item.length) >= 0
      continue
    endif
    return item
  endwhile
  return {}
enddef

def Candidates(state: dict<any>): list<dict<any>>
  if state.kind ==# 'ranges'
    return state.ranges
  endif
  var seed = state.items[0]
  return CachedOccurrences(state.word, get(state, 'anchor', [seed.lnum, seed.col - 1]),
    state.kind ==# 'literal')
enddef

def Following(state: dict<any>): dict<any>
  var source = Candidates(state)
  var primary = state.items[state.primary]
  var at = LowerBound(source, primary)
  var candidate = NextCandidate(state, source, at)
  # A word scan starts at the first selected item. If that item is
  # primary, an earlier candidate already proves this page reached EOF.
  if state.kind ==# 'ranges' || len(source) < MaximumSelections()
      || (state.kind ==# 'word' && state.primary == 0 && !empty(candidate))
      || (!empty(candidate) && ComparePosition(candidate, primary) > 0
      && at < len(source) && ComparePosition(source[at], primary) == 0)
    return candidate
  endif
  # A full page can hide hits beyond the primary. Rotate the page instead
  # of jumping to an earlier skipped match or treating the cap as EOF.
  var first = [primary.lnum, primary.col - 1 + primary.length]
  var page = CachedOccurrences(state.word, first, state.kind ==# 'literal')
  var next = NextCandidate(state, page, LowerBound(page, primary))
  if state.kind ==# 'literal' && !empty(next)
    # A rotated scan of repeated text (e.g. "aa" in "aaaaa") can intersect
    # the original anchor after wrapping. Keep only disjoint ranges.
    for selected in state.items
      if next.lnum == selected.lnum && next.col < selected.col + selected.length
          && selected.col < next.col + next.length
        return {}
      endif
    endfor
  endif
  return next
enddef

# One keystroke (including its count) produces one history entry, one
# repaint and one notification. AddItem() never publishes a partial set.
def ExtendMatches(state: dict<any>, amount: number, seeded: bool)
  var changed = seeded
  var remaining = amount
  var cap = MaximumSelections()
  if remaining > 1 && len(state.items) < cap && !get(state, 'mixed', false)
    # A new scan starts at its seed and may include a wrapped prefix.
    # For a full page of a running session let Following() handle the
    # wrap. Literal matches on rotated pages need its overlap checks.
    var items = Candidates(state)
    var primary = state.items[state.primary]
    var at = LowerBound(items, primary)
    var complete = seeded || state.kind ==# 'ranges' || len(items) < cap
    if at < len(items) && ComparePosition(items[at], primary) == 0
        && (state.kind !=# 'literal' || complete)
      var limit = complete ? len(items) - 1 : len(items) - at - 1
      for step in range(1, limit)
        var item = items[(at + step) % len(items)]
        if !changed
          if has_key(state.keys, Key(item))
            continue
          endif
          Remember()
        endif
        if !AddItem(state, item)
          continue
        endif
        changed = true
        remaining -= 1
        if remaining == 0 || len(state.items) == cap
          break
        endif
      endfor
    endif
  endif
  while remaining > 0 && len(state.items) < cap
    var candidate = Following(state)
    if empty(candidate)
      break
    endif
    if !changed
      Remember()
    endif
    if !AddItem(state, candidate)
      break
    endif
    changed = true
    remaining -= 1
  endwhile
  if changed
    Refresh()
  endif
enddef

export def SelectNext(amount: number = 1)
  if !&l:modifiable || &l:readonly || amount < 1
    return
  endif
  var state = ActionState()
  var seeded = empty(state.items)
  if seeded
    var first = WordAtCursor()
    if empty(first)
      return
    endif
    Remember()
    state.kind = 'word'
    state.word = first.word
    AddItem(state, {lnum: first.lnum, col: first.col, length: first.length})
  elseif state.kind ==# 'vertical'
    return
  endif
  ExtendMatches(state, amount, seeded)
enddef

def Focus(state: dict<any>)
  var item = state.items[state.primary]
  cursor(item.lnum, item.col)
  normal! zv
  Refresh()
enddef

export def FocusAt(lnum: number, col: number, revision: number): bool
  var state = LiveState(bufnr())
  if empty(state) || revision != get(b:, 'simplemulti_revision', 0)
    return false
  endif
  var index = indexof(state.items, (_, item) => item.lnum == lnum && item.col == col)
  if index < 0
    return false
  endif
  state.primary = index
  Focus(state)
  return true
enddef

export def Cycle(delta: number)
  var state = ActionState()
  var size = len(state.items)
  if size > 0
    state.primary = (state.primary + delta % size + size) % size
    Focus(state)
  endif
enddef

# Like "move last selection to next match". Never drop the last match if
# there is no replacement. A full word scan page may still have more hits
# past its cap, so ask for the next page from the primary when needed.
export def Skip()
  var state = ActionState()
  if empty(state.items) || state.kind ==# 'vertical'
    return
  endif
  var previous = state.items[state.primary]
  var candidate = Following(state)
  if !empty(candidate)
    Remember()
    remove(state.keys, Key(previous))
    state.items[state.primary] = candidate
    state.keys[Key(candidate)] = true
    Focus(state)
  endif
enddef

def ReplaceSelections(state: dict<any>, items: list<dict<any>>, primary: number = 0)
  state.mixed = false
  state.items = copy(items)
  state.keys = {}
  for item in state.items
    state.keys[Key(item)] = true
  endfor
  state.primary = empty(state.items) ? -1 : primary
  state.changedtick = b:changedtick
  Refresh()
enddef

export def SelectAll()
  var state = ActionState()
  if !empty(state.items) && state.kind !=# 'word'
    if state.kind !=# 'vertical'
      var source = Candidates(state)
      var items = source[: MaximumSelections() - 1]
      if items !=# state.items
        Remember()
        ReplaceSelections(state, items)
      endif
    endif
    return
  endif
  # No selections means no live session, even if a previous zero-result scan
  # left its word behind (for example after 'iskeyword' changed).  Re-read the
  # cursor so one vanished word cannot lock every later SelectAll onto itself.
  if empty(state.items)
    var first = WordAtCursor()
    if empty(first)
      state.word = ''
      state.keys = {}
      state.primary = -1
      Refresh()
      return
    endif
    state.kind = 'word'
    state.word = first.word
  endif
  # copy(): CachedOccurrences() hands back the list it is holding onto, and
  # AddItem() and RemoveCurrent() mutate state.items in place.  Without the
  # copy a later <C-n> or <C-x> would edit the cache from under the next press.
  var items = CachedOccurrences(state.word)
  if items !=# state.items
    Remember()
    ReplaceSelections(state, items)
  endif
enddef

# A column inside a multi-byte character (or between its base and a
# combining mark) must never be passed to strpart() as an edit boundary.
def Boundary(text: string, offset: number): bool
  if offset < 0 || offset > strlen(text)
    return false
  elseif offset == 0 || offset == strlen(text)
    return true
  endif
  var next = char2nr(strpart(text, offset, 4))
  if next >= 0x903 && next <= 0x1d172 && Spacing.IsMark(next)
    return false
  endif
  # Regional indicators pair from the left. A validated boundary at the
  # start of the slice guarantees the run starts on a whole flag.
  if next >= 0x1f1e6 && next <= 0x1f1ff && offset >= 4
    var start = match(strpart(text, 0, offset), '\m[🇦-🇿]\+$')
    if start >= 0 && (offset - start) % 8 == 4
      return false
    endif
  endif
  # Vim treats joiners and emoji modifiers as separate characters. Reject
  # both edges of a joiner and the gap before an attached skin tone.
  return (next < 128 || byteidx(text, charidx(text, offset)) == offset)
    && next != 0x200d && (next < 0x1f3fb || next > 0x1f3ff)
    && (offset < 3 || strpart(text, offset - 3, 3) !=# "\u200d")
enddef

def ComparePosition(left: dict<any>, right: dict<any>): number
  return left.lnum == right.lnum ? left.col - right.col : left.lnum - right.lnum
enddef

# Most whole-file scans already produce file order. Only sort a private
# copy when wrapping, skipping or adding upward cursors disturbed it.
def FileOrder(items: list<dict<any>>): list<dict<any>>
  var lnum = 0
  var col = 0
  for item in items
    if item.lnum < lnum || (item.lnum == lnum && item.col < col)
      return sort(copy(items), ComparePosition)
    endif
    lnum = item.lnum
    col = item.col
  endfor
  return items
enddef

# End-exclusive boundary shared by per-line editing commands.
def GroupEnd(ordered: list<dict<any>>, start: number, per_line: bool): number
  if !per_line
    return len(ordered)
  endif
  var stop = start + 1
  while stop < len(ordered) && ordered[stop].lnum == ordered[start].lnum
    stop += 1
  endwhile
  return stop
enddef

def SingleLinePattern(pattern: string): bool
  # A branch that needs buffer context could silently disappear from a
  # disjunction in a line-by-line search. Refuse common buffer-only atoms.
  var atoms = substitute(pattern, '\\\\', '', 'g')
  var position = '%\%([V''^$]\|#\%(=\)\@!\|[<>]\=\d\+l\)'
  var invalid = atoms =~# '\m\\[n_]' || atoms =~# ('\m\\' .. position)
  if !invalid && stridx(atoms, '\v') >= 0
    # In very magic mode a position starts with % rather than \%.
    for part in split(atoms, '\\[mMV]')
      var start = stridx(part, '\v')
      if start >= 0 && strpart(part, start) =~# ('\m' .. position)
        invalid = true
        break
      endif
    endfor
  endif
  if invalid
    echo '[SimpleMulti] Use a single-line pattern without buffer-position atoms'
    return false
  endif
  return true
enddef

def SearchFlags(query: string, smart: bool = true): string
  var pattern = query
  # matchstrpos() always starts in magic mode and leaves 'smartcase' to us.
  # Keep a user-specified engine selector at byte zero (E1281).
  var flags = &magic ? '' : '\M'
  # An escaped directive such as \V or \Z is not an uppercase search term.
  if smart && &ignorecase && &smartcase
    var plain = substitute(pattern, '\\.', '', 'g')
    if plain !=# tolower(plain)
      flags ..= '\C'
    endif
  endif
  if flags !=# ''
    var engine = matchstr(pattern, '^\\%#=[012]')
    pattern = engine .. flags .. strpart(pattern, strlen(engine))
  endif
  return pattern
enddef

# Rebuild the provider set too, so SelectAll cannot resurrect rejected items.
export def Filter(query: string, invert: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state) || empty(query) || !SingleLinePattern(query)
    return false
  endif
  var pattern = SearchFlags(query)
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Filtering requires text selections'
    return false
  endif
  var kept: list<dict<any>> = []
  try
    for i in range(len(ordered))
      if (match(texts[i], pattern) >= 0) != invert
        add(kept, ordered[i])
      endif
    endfor
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  endtry
  return Refine(state, kept)
enddef

# An earlier RemoveCurrent can leave candidates outside the live set.
# Freeze even an all-matching subset before a later SelectAll or Skip.
def Refine(state: dict<any>, ranges: list<dict<any>>, preferred: dict<any> = {}): bool
  if empty(ranges)
    echo '[SimpleMulti] No selections would remain'
    return false
  endif
  if !&l:modifiable || &l:readonly || len(ranges) > MaximumSelections()
    return false
  endif
  if state.kind ==# 'ranges' && ranges == get(state, 'ranges', [])
    return true
  endif
  return SelectRanges(ranges, preferred)
enddef

# Match each detached selection independently. Keep the full string for
# subsequent matches so ^ and word boundaries are local to the selection,
# not to the unconsumed suffix. The ! form keeps the gaps between hits.
export def Extract(query: string, invert: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state) || !&l:modifiable || &l:readonly || empty(query) || !SingleLinePattern(query)
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Extraction requires text selections'
    return false
  endif
  var pattern = SearchFlags(query)
  var cap = MaximumSelections()
  var hits = 0
  var ranges: list<dict<any>> = []
  var preferred: dict<any> = {}
  try
    for i in range(len(ordered))
      var item = ordered[i]
      var text = texts[i]
      var before = len(ranges)
      var start = 0
      var delimiter = ''
      while true
        var hit = matchstrpos(text, pattern, start, 1)
        if hit[1] < 0
          if invert && start < item.length
            add(ranges, {lnum: item.lnum, col: item.col + start, length: item.length - start})
          endif
          break
        endif
        if hit[1] < start || hit[2] <= hit[1]
          echo '[SimpleMulti] Pattern contains an empty or overlapping match'
          return false
        endif
        # Bound the work even when every hit is an adjacent delimiter.
        hits += 1
        if hits > cap
          echo $'[SimpleMulti] More than {cap} matches. Narrow the pattern or group delimiters'
          return false
        endif
        var left = invert ? start : hit[1]
        var right = invert ? hit[1] : hit[2]
        if right > left
          add(ranges, {lnum: item.lnum, col: item.col + left, length: right - left})
        elseif start > 0 && !Boundary(delimiter .. strpart(hit[0], 0, 4), strlen(delimiter))
          # Adjacent delimiters leave no gap for CheckRanges to validate.
          echo '[SimpleMulti] Delimiters split a character'
          return false
        endif
        if invert
          delimiter = hit[0]
        endif
        start = hit[2]
      endwhile
      if len(ranges) > cap
        echo $'[SimpleMulti] More than {cap} selections. Narrow the pattern'
        return false
      endif
      if item is state.items[state.primary] && len(ranges) > before
        preferred = ranges[before]
      endif
    endfor
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  endtry
  return Refine(state, ranges, preferred)
enddef

def ColumnChoices(lead: string): list<string>
  var choices: list<string> = []
  if lead =~# '\m^[+-]\=\d*$'
    var shape = GridShape(EditableState())
    if !empty(shape)
      var sign = matchstr(lead, '\m^[+-]')
      for i in range(1, shape[1])
        add(choices, sign .. i)
      endfor
    endif
  endif
  return choices
enddef

export def CompleteSlice(lead: string, cmdline: string, pos: number): list<string>
  var prefix = strpart(cmdline, 0, pos - strlen(lead))
  var choices: list<string> = []
  if prefix =~# '\mSimpleMultiSlice!\=\s\+$'
    choices = ['odd', 'even', 'line', 'value']
  elseif prefix =~# '\mSimpleMultiSliceRows!\=\s\+$'
      || prefix =~# '\mSimpleMultiSlice!\=\s\+\%(line\|value\)\s\+$'
    choices = ['odd', 'even']
  else
    var spec = matchstr(prefix, '\mSimpleMultiSliceRows!\=\s\+\zs\S\+\ze\s\+$')
    if !empty(spec) && !empty(simpleslice#Parse(spec))
      choices = ColumnChoices(lead)
    endif
  endif
  return filter(choices, (_, name) => stridx(name, lead) == 0)
enddef

# Each position in the mask represents one selection or a complete row.
# Walk the ordered fields so interleaved groups stay in source order.
def RefineMask(state: dict<any>, ordered: list<dict<any>>, mask: list<bool>, cols: number = 1): bool
  var kept: list<dict<any>> = []
  for i in range(len(ordered))
    if mask[i / cols]
      add(kept, ordered[i])
    endif
  endfor
  return Refine(state, kept, state.items[state.primary])
enddef

export def Slice(args: string, invert: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state) || !&l:modifiable || &l:readonly
    return false
  endif
  var fields = split(args, '\m[ \t]\+')
  var mode = len(fields) == 2 ? fields[0] : ''
  var bounds = len(fields) == 1 || mode ==# 'line' || mode ==# 'value'
    ? simpleslice#Parse(fields[-1]) : []
  if empty(bounds)
    echo '[SimpleMulti] Expected [line or value] odd, even, index or start:end[:step]'
    return false
  endif
  if indexof(state.items, (_, item) => item.length == 0) >= 0
    echo '[SimpleMulti] Slicing requires text selections'
    return false
  endif
  var ordered = FileOrder(state.items)
  var keys: list<string> = mode ==# 'value' ? SelectedText(ordered)
    : mode ==# 'line' ? mapnew(ordered, (_, item) => string(item.lnum)) : repeat(['all'], len(ordered))
  return RefineMask(state, ordered, simpleslice#Select(keys, bounds, invert))
enddef

# Keep one span per selected row. A vertical cursor also identifies a row.
# As with the public range API, zero-length spans cannot enter this set.
export def Lines(whole: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state)
    return false
  endif
  var ranges: list<dict<any>> = []
  for lnum in SelectionLines()
    var text = getline(lnum)
    var content = whole ? text : trim(text, " \t")
    if !empty(content)
      add(ranges, {lnum: lnum, col: whole ? 1 : stridx(text, content) + 1,
        length: strlen(content)})
    endif
  endfor
  return Refine(state, ranges)
enddef

# Stable, file-ordered distinct values. Keep the original spelling and
# position of the first match even when the search wrapped from the end.
export def Unique(foldcase: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state)
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Deduplication requires text selections'
    return false
  endif
  var seen: dict<bool> = {}
  var kept: list<dict<any>> = []
  for i in range(len(ordered))
    var key = foldcase ? tolower(texts[i]) : texts[i]
    if !has_key(seen, key)
      seen[key] = true
      add(kept, ordered[i])
    endif
  endfor
  return Refine(state, kept)
enddef

export def CompleteCount(lead: string, cmdline: string, pos: number): list<string>
  var prefix = strpart(cmdline, 0, pos - strlen(lead))
  if prefix =~# '\mSimpleMultiCount\%(Rows\)\=!\=\s\+$'
    return filter(['1', '2', '2:', ':2', '2:3'], (_, spec) => stridx(spec, lead) == 0)
  endif
  var spec = matchstr(prefix, '\mSimpleMultiCountRows!\=\s\+\zs\S\+\ze\s\+$')
  return empty(spec) || empty(simpleslice#ParseCount(spec)) ? []
    : filter(ColumnChoices(lead), (_, name) => stridx(name, lead) == 0)
enddef

const COUNT_SYNTAX = '[SimpleMulti] Expected a positive count N, N:M, N: or :M'

# Keep whole groups. Each member of a group has the same total, including
# the first occurrence even when other values are interleaved.
export def Count(args: string, invert: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state) || !&l:modifiable || &l:readonly
    return false
  endif
  var bounds = simpleslice#ParseCount(trim(args, " \t"))
  if empty(bounds)
    echo COUNT_SYNTAX
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Comparing occurrences requires text selections'
    return false
  endif
  return RefineMask(state, ordered, simpleslice#SelectCount(texts, bounds, invert))
enddef

export def Repeated(invert: bool = false): bool
  return Count('2:', invert)
enddef

# Collect variable-width matches from live source lines. A count-only
# :substitute would replace the user's repeat-substitute expression even
# with :keeppatterns. Use the same bounded scan as literal selections.
export def Search(first: number, last: number, query: string = ''): bool
  var pattern = query ==# '' ? @/ : query
  if empty(pattern)
    echo '[SimpleMulti] Search with / first or supply a pattern'
    return false
  endif
  if !&l:modifiable || &l:readonly || first < 1 || last < first || last > line('$')
    return false
  endif
  if !SingleLinePattern(pattern)
    return false
  endif
  pattern = SearchFlags(pattern)
  var cap = MaximumSelections()
  var ranges: list<dict<any>> = []
  try
    ranges = ScanOccurrences(pattern, '', cap, [first, 0], [last, -1])
  catch /^SimpleMulti:/
    echo '[SimpleMulti] Pattern contains an empty or overlapping match'
    return false
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  endtry
  if len(ranges) > cap
    echo $'[SimpleMulti] More than {cap} matches. Narrow the pattern or line range'
    return false
  elseif empty(ranges)
    echo '[SimpleMulti] No single-line matches'
    return false
  endif
  if !SelectRanges(ranges)
    echo '[SimpleMulti] Invalid match boundaries'
    return false
  endif
  return true
enddef

export def SearchVisual()
  var a = line('v')
  var z = line('.')
  execute "normal! \<Esc>"
  Search(min([a, z]), max([a, z]))
enddef

# Public hand-off for semantic providers. Validate the complete snapshot
# before replacing any existing selections. Do not retain caller-owned data
# or fall back to a buffer-wide text scan on a later SelectAll().
export def SelectRanges(ranges: list<any>, preferred: dict<any> = {}): bool
  if !empty(preferred) && (type(get(preferred, 'lnum', '')) != v:t_number
      || type(get(preferred, 'col', '')) != v:t_number || preferred.lnum < 1 || preferred.col < 1)
    return false
  endif
  return InstallRanges(ranges, preferred)
enddef

def InstallRanges(ranges: list<any>, preferred: dict<any>): bool
  if !&l:modifiable || &l:readonly
    return false
  endif
  var source = CheckedRanges(ranges, line('$'))
  return !empty(source) && ActivateRanges(source, preferred)
enddef

# Preflight a snapshot before switching buffers. The final SelectRanges()
# still revalidates the destination buffer when the provider opens it.
export def ValidateRanges(lines: list<string>, ranges: list<any>): bool
  return !empty(CheckedRanges(ranges, len(lines), lines))
enddef

def CheckedRanges(ranges: list<any>, line_count: number, lines: list<string> = []): list<dict<any>>
  if line_count < 1 || empty(ranges) || len(ranges) > MaximumSelections()
    return []
  endif
  var source: list<dict<any>> = []
  for item in ranges
    if type(item) != v:t_dict || type(get(item, 'lnum', '')) != v:t_number
        || type(get(item, 'col', '')) != v:t_number
        || type(get(item, 'length', '')) != v:t_number
        || item.lnum < 1 || item.lnum > line_count || item.col < 1 || item.length < 1
      return []
    endif
    add(source, {lnum: item.lnum, col: item.col, length: item.length})
  endfor
  source = FileOrder(source)
  return CheckRanges(source, lines) ? source : []
enddef

# Check ordered spans, using only the gap after the previous boundary.
# A text filter can keep a subset but cannot hide invalid source spans.
def CheckRanges(source: list<dict<any>>, lines: list<string> = [],
    pattern: string = '', selected: list<dict<any>> = [], cap: number = 0): bool
  var row = 0
  var text = ''
  var size = 0
  var base = 0
  var stop = 0
  for item in source
    if item.lnum != row
      row = item.lnum
      text = empty(lines) ? getline(row) : lines[row - 1]
      size = strlen(text)
      base = 0
      stop = 0
    elseif stop > 8192 && stop >= size - stop
      # Vim9 can copy the entire string for each strpart(). Retire a
      # large, validated prefix when it halves the remaining input.
      text = strpart(text, stop)
      base += stop
      size -= stop
      stop = 0
    endif
    var start = item.col - 1 - base
    # stop is a validated character boundary. Pass only the gap or match
    # plus the next codepoint to Boundary(). Copying and walking from byte
    # zero for every endpoint rescanned a long CJK prefix up to 2,000 times.
    var gap = start - stop
    if gap < 0 || item.length > size - start
        || (gap > 0 && !Boundary(strpart(text, stop, gap + 6), gap))
        || !Boundary(strpart(text, start, item.length + 6), item.length)
      if empty(lines)
        echo '[SimpleMulti] Ranges overlap or split a character'
      endif
      return false
    endif
    stop = start + item.length
    if cap > 0 && (pattern ==# '' || match(strpart(text, start, item.length), pattern) >= 0)
      if len(selected) >= cap
        echo $'[SimpleMulti] More than {cap} matches. Narrow the pattern or line range'
        return false
      endif
      add(selected, item)
    endif
  endfor
  return true
enddef

def ActivateRanges(selected: list<dict<any>>, preferred: dict<any>): bool
  var focus_row = get(preferred, 'lnum', line('.'))
  var focus_col = get(preferred, 'col', col('.'))
  var primary = 0
  var from_list = false
  for i in range(len(selected))
    var item = selected[i]
    if has_key(item, 'current_result')
      remove(item, 'current_result')
      if !from_list
        primary = i
        from_list = true
      endif
    elseif !from_list && item.lnum == focus_row && focus_col >= item.col
        && focus_col < item.col + item.length
      primary = i
    endif
  endfor
  # An identical search may change focus but must not fork history.
  # Still publish the revision to cancel outstanding prompts and pastes.
  # A reduced provider is a change even if the active fields are the same.
  var previous = LiveState(bufnr())
  if get(previous, 'kind', '') !=# 'ranges' || selected !=# previous.items
      || selected !=# get(previous, 'ranges', [])
    Remember()
  endif
  var state = EmptyState()
  state.kind = 'ranges'
  state.ranges = selected
  b:simplemulti_state = state
  ReplaceSelections(state, selected, primary)
  return true
enddef

# <ScriptCmd> runs before Vim updates '< and '>. Read the live anchor, then
# leave Visual mode without yanking, changing a register or moving a mark.
export def SelectVisual(all: bool)
  if !&l:modifiable || &l:readonly
    return
  endif
  var live = index(['v', 'V', "\<C-v>"], mode()) >= 0
  var kind = live ? mode() : visualmode()
  var a = getpos(live ? 'v' : "'<")
  var bpos = getpos(live ? '.' : "'>")
  if a[1] < 1 || a[1] != bpos[1] || index(['v', 'V'], kind) < 0
    echo '[SimpleMulti] Select text on one line'
    return
  endif
  var text = getline(a[1])
  var start = kind ==# 'V' ? 0 : min([a[2], bpos[2]]) - 1
  var stop = kind ==# 'V' ? strlen(text) : min([strlen(text), max([a[2], bpos[2]]) - 1])
  if stop < strlen(text) && (&selection !=# 'exclusive' || start == stop)
    stop += strlen(matchstr(text, '.', stop))
  endif
  if start >= stop || !Boundary(text, start) || !Boundary(text, stop)
    return
  endif
  if live
    execute "normal! \<Esc>"
  endif
  Remember()
  var state = EmptyState()
  state.kind = 'literal'
  state.word = strpart(text, start, stop - start)
  state.anchor = [a[1], start]
  b:simplemulti_state = state
  var seed = {lnum: a[1], col: start + 1, length: stop - start}
  if all
    var source = CachedOccurrences(state.word, state.anchor, true)
    cursor(seed.lnum, seed.col)
    ReplaceSelections(state, source, max([0, index(source, seed)]))
  else
    AddItem(state, seed)
    ExtendMatches(state, 1, true)
  endif
enddef

export def Vertical(delta: number, amount: number = 1)
  if (delta != 1 && delta != -1) || amount < 1 || !&l:modifiable || &l:readonly
    return
  endif
  var state = ActionState()
  var target_vcol: number
  var changed: bool = empty(state.items)
  if changed
    Remember()
    state.kind = 'vertical'
    target_vcol = virtcol('.', true)[0]
    AddItem(state, {lnum: line('.'), col: min([col('.'), strlen(getline('.')) + 1]),
      length: 0, vcol: target_vcol})
  elseif state.kind ==# 'ranges'
    return
  endif
  var primary = state.items[state.primary]
  target_vcol = get(primary, 'vcol', virtcol([primary.lnum, primary.col], true)[0])
  var target_line = primary.lnum + delta
  # Keep the screen column as the session walks across tabs and short lines.
  # Clamping a short row's byte column into the next primary used to collapse
  # every later cursor to that row's end, and a tab's one byte was mistaken for
  # one screen cell.  Edits still clamp to the actual end of a short row; vcol
  # only remembers where a later, longer row should land.
  var remaining = amount
  while remaining > 0 && len(state.items) < MaximumSelections()
      && target_line >= 1 && target_line <= line('$')
    var target_col = target_vcol >= virtcol([target_line, '$'])
      ? strlen(getline(target_line)) + 1 : virtcol2col(0, target_line, target_vcol)
    var item = {lnum: target_line, col: max([1, target_col]), length: 0, vcol: target_vcol}
    if !has_key(state.keys, Key(item)) && (state.kind ==# 'vertical'
        || indexof(state.items, (_, other) => other.lnum == target_line
          && target_col >= other.col && target_col < other.col + other.length) < 0)
      if !changed
        Remember()
      endif
      AddItem(state, item)
      remaining -= 1
      changed = true
    endif
    target_line += delta
  endwhile
  if changed
    Refresh()
  endif
enddef

export def RemoveCurrent()
  var state = ActionState()
  if state.primary < 0 || state.primary >= len(state.items)
    return
  endif
  if len(state.items) == 1
    Clear()
  else
    Remember()
    remove(state.keys, Key(state.items[state.primary]))
    remove(state.items, state.primary)
    state.primary = min([state.primary, len(state.items) - 1])
    Focus(state)
  endif
enddef

# Capitalize the first cased letter, even after a prefix such as __ or 2.
# The input is already lowercase. A case change can alter its byte width.
def InitialUpper(lower: string): string
  var offset = 0
  for c in lower
    var upper = toupper(c)
    if c !=# upper
      return strpart(lower, 0, offset) .. upper .. strpart(lower, offset + strlen(c))
    endif
    offset += strlen(c)
  endfor
  return lower
enddef

def CaseStyle(text: string): string
  var lower = tolower(text)
  var upper = toupper(text)
  if lower ==# upper
    return 'literal'
  elseif text ==# upper
    return 'upper'
  elseif text ==# lower
    return 'lower'
  endif
  return text ==# InitialUpper(lower) ? 'initial' : 'literal'
enddef

# Validate the seams as we assemble a line. Slicing a finished megabyte
# line for every result would repeatedly copy the whole line in Vim9.
def WholeBoundary(left: string, right: string): bool
  return left ==# '' || right ==# '' || Boundary(left .. strpart(right, 0, 6), strlen(left))
enddef

# Each result occupies one part. A gap may span several parts after
# insertions or empty replacements. Treat it as one string to pair runs
# of regional indicators from the previous validated boundary.
def ResultGap(parts: list<string>, previous: number, following: number): bool
  var left = previous < 0 ? '' : parts[previous]
  if previous + 1 < following
    var gap = previous + 2 == following ? parts[previous + 1]
      : join(parts[previous + 1 : following - 1], '')
    if gap !=# ''
      if !WholeBoundary(left, gap)
        return false
      endif
      left = gap
    endif
  endif
  return following == len(parts) || WholeBoundary(left, parts[following])
enddef

# Compiled Vim9 can copy the whole input for each strpart(). For a long
# line, keep a window containing the current gap and field plus nearby
# bytes. A huge untouched suffix should cost one copy, not one per field.
const FIELD_WINDOW = 8192

# Assemble each affected line once in buffer order. This also fixes the
# order for register distribution when selection wrapped past the last line.
def Plan(items: list<dict<any>>, kind: string, values: list<string>,
    sources: dict<string> = {}, result: dict<any> = {}): list<dict<any>>
  var rows: list<dict<any>> = []
  # The prompt preview and the final edit use the same variants. Build
  # them once per plan, even when a line contains hundreds of matches.
  var variants: dict<string> = {}
  if kind ==# 'replace!'
    var lower = tolower(values[0])
    var upper = toupper(values[0])
    if lower !=# upper
      variants = {literal: values[0], lower: lower, upper: upper, initial: InitialUpper(lower)}
    endif
  endif
  var keep_case = !empty(variants)
  var track = !empty(result) && kind !=# 'delete'
  var inserting = kind ==# 'insert' || kind ==# 'append'
  var i = 0
  while i < len(items)
    var lnum = items[i].lnum
    var before = empty(sources) ? getline(lnum) : sources[lnum]
    var size = strlen(before)
    var text = size > FIELD_WINDOW * 2 ? '' : before
    var limit = strlen(text)
    var base = 0
    var parts: list<string> = []
    var offset = 0
    var first = items[i].col
    var shift = 0
    var previous = -1
    while i < len(items) && items[i].lnum == lnum
      var item = items[i]
      var start = item.col - 1
      if start < offset || item.length > size - start
        return []
      endif
      if start + item.length > limit
        if start - offset > FIELD_WINDOW
          add(parts, strpart(before, offset, start - offset))
          offset = start
        endif
        base = offset
        text = strpart(before, base, max([FIELD_WINDOW, start + item.length - base]))
        limit = base + strlen(text)
      endif
      if start > offset
        add(parts, strpart(text, offset - base, start - offset))
      endif
      if kind ==# 'append'
        add(parts, strpart(text, start - base, item.length))
      endif
      if kind ==# 'align'
        # Padding belongs to the gap. Reselect must target the original
        # field even on lines where this particular column needed no pad.
        if values[i] !=# ''
          add(parts, values[i])
          shift += strlen(values[i])
        endif
        add(parts, strpart(text, start - base, item.length))
      elseif kind ==# 'surround'
        add(parts, values[0] .. strpart(text, start - base, item.length) .. values[1])
      elseif keep_case
        add(parts, variants[CaseStyle(strpart(text, start - base, item.length))])
      elseif kind !=# 'delete'
        add(parts, values[len(values) == 1 ? 0 : i])
      endif
      # Only the full edit tracks results. Record every nonempty output,
      # including unchanged slots/rows, before adding a retained suffix.
      # Insert and append select just the new bytes. Surround includes
      # both delimiters and the selected text between them.
      if track
        var width = strlen(parts[-1])
        if width > 0
          var next = len(parts) - 1
          if !ResultGap(parts, previous, next)
            track = false
            result.items = []
          else
            previous = next
            var col = item.col + shift + (kind ==# 'append' ? item.length : 0)
            if item is result.current
              result.primary = len(result.items)
            endif
            add(result.items, {lnum: lnum, col: col, length: width})
          endif
        endif
        shift += width - (inserting ? 0 : item.length)
      endif
      if kind ==# 'insert'
        add(parts, strpart(text, start - base, item.length))
      endif
      offset = start + item.length
      i += 1
    endwhile
    add(parts, offset == size ? '' : strpart(before, offset))
    if track && previous >= 0 && !ResultGap(parts, previous, len(parts))
      track = false
      result.items = []
    endif
    var after = join(parts, '')
    if after !=# before
      add(rows, {lnum: lnum, before: before, after: after, col: first})
    endif
  endwhile
  return rows
enddef

def Apply(ordered: list<dict<any>>, kind: string, values: list<string>,
    clear_noop: bool = false): bool
  var state = State()
  var result = {items: [], primary: 0, current: get(state.items, state.primary, {})}
  var rows = kind ==# 'template' ? TemplatePlan(ordered, values[0], {}, result)
    : Plan(ordered, kind, values, {}, result)
  if empty(rows)
    if clear_noop
      Clear()
    endif
    return false
  endif
  # Alignment and grid edits must retain every field for Reselect.
  # Moving text can join two regional indicators into a single flag.
  if (kind ==# 'align' || kind ==# 'grid') && len(result.items) != len(ordered)
    echo '[SimpleMulti] Editing would split a character'
    return false
  endif
  s_applying = true
  try
    var first = true
    for row in rows
      if !first
        undojoin
      endif
      if setline(row.lnum, row.after) != 0
        return false
      endif
      first = false
    endfor
    # Adjacent replacements can form one character (combining marks,
    # flags, ZWJ). Commit the text as usual, but never offer a partial
    # character to the next edit. Publish before Clear() notifies observers.
    ForgetResult(bufnr())
    if !empty(result.items)
      s_results[bufnr()] = {items: result.items, primary: result.primary,
        tick: b:changedtick, file: expand('%:p'), encoding: &encoding}
    endif
  finally
    s_applying = false
    Clear()
  endtry
  return true
enddef

def NumberFields(fields: list<string>): list<number>
  if len(fields) > 3
    return []
  endif
  var values = [1, 1, 0]
  for [i, field] in items(fields)
    var parsed = simpleslice#Decimal(field)
    if empty(parsed)
      return []
    endif
    values[i] = parsed[0]
  endfor
  return values[2] >= 0 && values[2] <= 64 ? values : []
enddef

def AdditionOverflows(value: number, step: number): bool
  return (step > 0 && value > v:numbermax - step)
    || (step < 0 && value < v:numbermin - step)
enddef

def EditableState(): dict<any>
  var state = LiveState(bufnr())
  return empty(state) || !&l:modifiable || &l:readonly || &undolevels < 0
    || len(state.items) > MaximumSelections() ? {} : state
enddef

# Advance a private [value, step, width] counter. Multiplying step by i
# can overflow even when each term crossing zero is representable.
def NumberValue(fields: list<number>, advance: bool): string
  if advance
    if AdditionOverflows(fields[0], fields[1])
      return ''
    endif
    fields[0] += fields[1]
  endif
  return printf('%0*d', fields[2] + (fields[0] < 0 ? 1 : 0), fields[0])
enddef

export def Number(args: string = ''): bool
  var state = EditableState()
  if empty(state)
    return false
  endif
  var fields = NumberFields(split(args, '\m[ \t]\+'))
  if empty(fields)
    echo '[SimpleMulti] Expected decimal start, step and digit width (0 to 64)'
    return false
  endif
  var values: list<string> = []
  for i in range(len(state.items))
    var value = NumberValue(fields, i > 0)
    if empty(value)
      echo '[SimpleMulti] Number sequence exceeds the Vim integer range'
      return false
    endif
    add(values, value)
  endfor
  return Apply(FileOrder(state.items), 'replace', values)
enddef

def AdjustedText(text: string, value: number): string
  # Pad only fields that already have leading zeros. Decrementing 10
  # gives 9, but 010 gives 009. Avoid abs(v:numbermin), which overflows.
  var original = trim(text, '+-', 1)
  var width = original[0] ==# '0' ? strlen(original) : 0
  var sign = value < 0 ? '-' : (text[0] ==# '+' ? '+' : '')
  var digits = trim(string(value), '-', 1)
  return sign .. repeat('0', max([0, width - strlen(digits)])) .. digits
enddef

export def Adjust(delta: string = ''): bool
  var state = EditableState()
  if empty(state)
    return false
  endif
  var amount = simpleslice#Decimal(empty(delta) ? '1' : delta)
  if empty(amount)
    echo '[SimpleMulti] Expected a signed decimal increment'
    return false
  endif
  var step = amount[0]
  if step == 0
    return false
  endif
  var ordered = FileOrder(state.items)
  var values = SelectedText(ordered)
  if empty(values)
    echo '[SimpleMulti] Select whole decimal integers'
    return false
  endif
  # Build all replacements before editing. Invalid or overflowing input
  # anywhere leaves the original selection, registers and undo tree alone.
  for [i, text] in items(values)
    var parsed = simpleslice#Decimal(text)
    if empty(parsed) || AdditionOverflows(parsed[0], step)
      echo $'[SimpleMulti] Selection {i + 1} needs a decimal integer and a result in range'
      return false
    endif
    values[i] = AdjustedText(text, parsed[0] + step)
  endfor
  return Apply(ordered, 'replace', values)
enddef

def Register(name: string): string
  if name ==# ''
    return '"'
  endif
  if name !~# '^[a-zA-Z0-9"*+]$' || (!has('clipboard') && name =~# '[*+]')
    echo '[SimpleMulti] Use a text register'
    return ''
  endif
  return name
enddef

# A detached snapshot for explicit clipboard actions, never a partial copy.
export def SelectionTexts(): list<string>
  var state = LiveState(bufnr())
  return empty(state) ? [] : SelectedText(FileOrder(state.items))
enddef

# Read each line once. A large suffix can be just as costly as a large
# prefix when many fields share the line. Window those reads as in Plan().
def SelectedText(ordered: list<dict<any>>, cursors: bool = false,
    sources: dict<string> = {}, byte_limit: number = 0): list<string>
  var rows: list<string> = []
  var lnum = 0
  var source = ''
  var text = ''
  var base = 0
  var limit = 0
  var remaining = byte_limit
  for item in ordered
    if item.length == 0 && !cursors
      return []
    endif
    if lnum != item.lnum
      lnum = item.lnum
      source = empty(sources) ? getline(lnum) : sources[lnum]
      var size = strlen(source)
      if byte_limit > 0
        remaining -= size
        if remaining < 0
          return []
        endif
      endif
      text = size > FIELD_WINDOW * 2 ? '' : source
      base = 0
      limit = strlen(text)
    endif
    var start = item.col - 1
    # Imported location-list entries can revisit an earlier field.
    if start < base || start + item.length > limit
      base = start
      text = strpart(source, base, max([FIELD_WINDOW, item.length]))
      limit = base + strlen(text)
    endif
    add(rows, strpart(text, start - base, item.length))
  endfor
  return rows
enddef

# Bound each preview as well as the final edit. A short repeated {text}
# can expand a large selection many times.
const TEMPLATE_BYTES = 16 * 1024 * 1024
const TEMPLATE_PREVIEW_BYTES = 1024 * 1024

def TemplateError(message: string, report: bool): list<dict<any>>
  if report
    echo '[SimpleMulti] ' .. message
  endif
  return []
enddef

# Find ASCII delimiters by byte. A regex matching the closing brace can
# consume or reject a combining mark intended for the preceding field.
def TemplateToken(pattern: string, offset: number): string
  var left = stridx(pattern, '{', offset)
  var right = stridx(pattern, '}', offset)
  if left == offset || right == offset
    var pair = strpart(pattern, offset, 2)
    if pair ==# '{{' || pair ==# '}}'
      return pair
    endif
    return left == offset && right > offset ? strpart(pattern, offset, right - offset + 1) : ''
  endif
  var stop = left < 0 ? right : right < 0 ? left : min([left, right])
  return stop < 0 ? strpart(pattern, offset) : strpart(pattern, offset, stop - offset)
enddef

# For each signed field index, count its bytes once per destination on
# that line. Only the shortest selected row matters for valid indices.
# Cache row ends too. Passing the full list to a helper once per row
# makes Vim walk the list repeatedly, even for two-field rows.
def TemplateColumns(items: list<dict<any>>): dict<any>
  var sizes: dict<number> = {}
  var ends: list<number> = []
  var first = 0
  var limit = len(items)
  while first < len(items)
    var stop = first + 1
    while stop < len(items) && items[stop].lnum == items[first].lnum
      stop += 1
    endwhile
    add(ends, stop)
    var cols = stop - first
    limit = min([limit, cols])
    for i in range(limit)
      sizes[i + 1] = get(sizes, i + 1, 0) + items[first + i].length * cols
      sizes[-i - 1] = get(sizes, -i - 1, 0) + items[stop - i - 1].length * cols
    endfor
    first = stop
  endwhile
  return {sizes: sizes, limit: limit, ends: ends}
enddef

def TemplateCheck(items: list<dict<any>>, shape: dict<any>, cache: dict<any>, budget: number): string
  # Reject amplification before copying any selected text. Exact lengths
  # can grow beyond the digit widths as counters advance or turn negative.
  var minimum = shape.width * len(items)
  if shape.need_text
    if !has_key(cache, 'bytes')
      var bytes = 0
      for item in items
        bytes += item.length
      endfor
      cache.bytes = bytes
    endif
    if cache.bytes > TEMPLATE_BYTES
      return 'Selected text exceeds 16 MiB'
    endif
    minimum += cache.bytes * shape.copies
  endif
  if !empty(shape.references)
    if !has_key(cache, 'columns')
      cache.columns = TemplateColumns(items)
    endif
    var limit = cache.columns.limit
    for ref in shape.references
      if ref.column > limit || ref.column < -limit
        return $'Field {ref.column} must exist on every selected line'
      endif
      minimum += cache.columns.sizes[ref.column]
    endfor
  endif
  cache.minimum = minimum
  return minimum > budget ? $'Template output exceeds {budget / (1024 * 1024)} MiB' : ''
enddef

# A preview contains a prefix of complete rows. Count matches on later
# lines once. Never display partial totals if reading them costs too much.
def TemplateTotals(originals: list<string>, cache: dict<any>): dict<number>
  if has_key(cache, 'all') && len(originals) < len(cache.all)
    var rest = SelectedText(cache.all[len(originals) :], true, {}, TEMPLATE_BYTES)
    return empty(rest) ? {} : simpleslice#Frequencies(originals + rest)
  endif
  return simpleslice#Frequencies(originals)
enddef

# Compile a single row of literal parts and reusable slots. A counter
# holds only its current state, even for thousands of selections.
def TemplatePlan(ordered: list<dict<any>>, pattern: string, sources: dict<string>,
    result: dict<any>, cache: dict<any> = {}): list<dict<any>>
  # Only the interactive preview passes excerpts. Confirmation always
  # reads the complete buffer and reports validation errors.
  var report = empty(sources)
  var size = strlen(pattern)
  if size > 4096
    return TemplateError('Use at most 4096 bytes in a template', report)
  elseif pattern =~# '\m[\r\n]'
    return TemplateError('Use single-line text', report)
  endif
  var parts: list<string> = []
  var texts: list<number> = []
  var counters: list<dict<any>> = []
  var positions: list<dict<any>> = []
  var references: list<dict<number>> = []
  var occurrence = false
  var count = false
  var width = 0
  var offset = 0
  var syntax = 'Expected a template field or doubled braces. See :help :SimpleMultiTemplate'
  while offset < size
    var token = TemplateToken(pattern, offset)
    if empty(token)
      return TemplateError(syntax, report)
    endif
    offset += strlen(token)
    var literal = ''
    if token ==# '{text}'
      add(texts, len(parts))
    elseif token[0] ==# '{' && token !=# '{{'
      var spec = split(strpart(token, 1, strlen(token) - 2), ':', true)
      var name = get(spec, 0, '')
      if name ==# 'field'
        var column = len(spec) == 2 ? simpleslice#Decimal(spec[1]) : []
        if empty(column) || column[0] == 0
          return TemplateError('Expected {field:N} with a nonzero decimal index', report)
        endif
        add(references, {index: len(parts), column: column[0]})
        add(parts, '')
        continue
      endif
      var position = index(['line', 'col', 'i', 'row', 'occurrence', 'count'], name) >= 0
      if (!position && name !=# 'n') || len(spec) > (position ? 2 : 4)
        return TemplateError(syntax, report)
      endif
      var fields = NumberFields([get(spec, 2, '1'), get(spec, 3, '1'), get(spec, 1, '0')])
      if empty(fields)
        return TemplateError(position ? 'Expected decimal width (0 to 64)'
          : 'Expected decimal width (0 to 64), start and step', report)
      endif
      if position
        occurrence = occurrence || name ==# 'occurrence'
        count = count || name ==# 'count'
        add(positions, {index: len(parts), name: name, width: fields[2]})
      else
        add(counters, {index: len(parts), fields: fields})
      endif
      width += max([1, fields[2]])
    else
      literal = token ==# '{{' || token ==# '}}' ? token[0] : token
      width += strlen(literal)
    endif
    add(parts, literal)
  endwhile
  if empty(texts) && empty(counters) && empty(positions) && empty(references)
    return TemplateError(syntax, report)
  endif
  var shape = {width: width, references: references, copies: len(texts),
    need_text: !empty(texts) || !empty(references) || occurrence || count}
  var error = TemplateCheck(report ? ordered : cache.all, shape, cache, TEMPLATE_BYTES)
  if !empty(error)
    return TemplateError(error, report)
  endif
  # Large batches can still have a small preview. Limit both work per
  # keystroke and the bytes expanded in just the sampled rows.
  if !report && (len(parts) * len(ordered) > 8192
      || (cache.minimum > TEMPLATE_PREVIEW_BYTES
        && !empty(TemplateCheck(ordered, shape, cache.sample, TEMPLATE_PREVIEW_BYTES))))
    return []
  endif
  if shape.need_text && !has_key(cache, 'originals')
    cache.originals = SelectedText(ordered, true, sources)
  endif
  var originals: list<string> = get(cache, 'originals', [])
  if count
    if !has_key(cache, 'totals')
      cache.totals = TemplateTotals(originals, cache)
    endif
    if empty(cache.totals)
      return []
    endif
  endif
  var seen: dict<number> = {}
  var values: list<string> = []
  var remaining = report ? TEMPLATE_BYTES : TEMPLATE_PREVIEW_BYTES
  var at = {line: 0, col: 0, i: 0, row: 0, occurrence: 0, count: 0}
  for i in range(len(ordered))
    if !empty(positions) || !empty(references)
      # Advance once per original selection, including insertion cursors.
      # The preview keeps all selections of each sampled line in file order.
      var item = ordered[i]
      if at.line != item.lnum
        at.row += 1
        at.i = 0
        at.line = item.lnum
        if !empty(references)
          var stop = cache.columns.ends[at.row - 1]
          for ref in references
            var target = ref.column > 0 ? i + ref.column - 1 : stop + ref.column
            parts[ref.index] = originals[target]
          endfor
        endif
      endif
      at.i += 1
      at.col = get(item, 'source_col', item.col)
      if occurrence
        at.occurrence = get(seen, originals[i], 0) + 1
        seen[originals[i]] = at.occurrence
      endif
      if count
        at.count = cache.totals[originals[i]]
      endif
      for slot in positions
        parts[slot.index] = printf('%0*d', slot.width, at[slot.name])
      endfor
    endif
    for index in texts
      parts[index] = originals[i]
    endfor
    for counter in counters
      var value = NumberValue(counter.fields, i > 0)
      if empty(value)
        return TemplateError('Number sequence exceeds the Vim integer range', report)
      endif
      parts[counter.index] = value
    endfor
    var replacement = join(parts, '')
    remaining -= strlen(replacement)
    if remaining < 0
      return TemplateError('Template output exceeds 16 MiB', report)
    endif
    add(values, replacement)
  endfor
  return Plan(ordered, 'replace', values, sources, result)
enddef

export def Template(pattern: string = ''): bool
  var state = EditableState()
  if empty(state)
    return false
  endif
  var value = pattern
  if empty(value)
    value = PromptValue('template', state, TemplatePlan)
    if empty(value) || EditableState() isnot state
      return false
    endif
  endif
  return Apply(FileOrder(state.items), 'template', [value])
enddef

# Filtered lists can replace the title, context and order. Keep an
# independent source identity on each entry, including its original span.
def LocationContext(): dict<any>
  return {simplemulti: true, winid: win_getid(), bufnr: bufnr(), changedtick: b:changedtick}
enddef

def LocationData(context: dict<any>, revision: number, item: dict<any>): dict<any>
  return extendnew(context, {revision: revision, lnum: item.lnum,
    col: item.col, length: item.length})
enddef

export def Loclist(): bool
  var state = LiveState(bufnr())
  var revision = get(b:, 'simplemulti_revision', 0)
  if empty(state) || type(revision) != v:t_number || revision < 1
    echo '[SimpleMulti] No active selections'
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Location lists require text selections'
    return false
  endif
  var context = LocationContext()
  var rows: list<dict<any>> = []
  var selected = 1
  for i in range(len(ordered))
    var item = ordered[i]
    if item is state.items[state.primary]
      selected = i + 1
    endif
    # Like :vimgrep, end_col is the first byte after the match.
    add(rows, {bufnr: context.bufnr, lnum: item.lnum, end_lnum: item.lnum,
      col: item.col, end_col: item.col + item.length, text: texts[i],
      user_data: LocationData(context, revision, item)})
  endfor
  if setloclist(context.winid, [], ' ', {nr: '$', title: 'SimpleMulti selections',
      items: rows, idx: selected, context: context}) != 0
    echo '[SimpleMulti] Could not create a location list'
    return false
  endif
  if exists('#User#SimpleResultsChanged')
    try
      silent doautocmd <nomodeline> User SimpleResultsChanged
    catch
      # A redraw hook cannot invalidate a successfully published list.
    endtry
  endif
  return true
enddef

# The selection may have been cleared since export. Require a common
# exported revision and check the current buffer's text tick.
export def FromLoclist(): bool
  var size = get(getloclist(0, {size: 0}), 'size', 0)
  if &l:readonly || !&l:modifiable
    echo '[SimpleMulti] Return to the editable source buffer'
    return false
  endif
  if size == 0 || size > MaximumSelections()
    echo '[SimpleMulti] Empty location list or selection limit exceeded'
    return false
  endif
  var info = getloclist(0, {items: 0, idx: 0})
  var context = LocationContext()
  var revision = -1
  var ranges: list<dict<any>> = []
  for row in info.items
    var data = get(row, 'user_data', 0)
    if empty(ranges) && type(data) == v:t_dict && type(get(data, 'revision', '')) == v:t_number
      revision = data.revision
    endif
    var item = {lnum: row.lnum, col: row.col, length: row.end_col - row.col}
    if revision < 1 || type(data) != v:t_dict || row.bufnr != context.bufnr
        || !row.valid || row.vcol || !empty(row.pattern) || row.end_lnum != row.lnum
        || item.lnum < 1 || item.lnum > line('$') || item.col < 1 || item.length < 1
        || data !=# LocationData(context, revision, item)
      echo '[SimpleMulti] Expected unchanged SimpleMulti entries in their original window and buffer'
      return false
    endif
    add(ranges, item)
  endfor
  if info.idx < 1 || info.idx > len(ranges)
      || SelectedText(ranges) !=# mapnew(info.items, (_, row) => row.text)
      || !InstallRanges(ranges, ranges[info.idx - 1])
    echo '[SimpleMulti] Invalid or overlapping location list entries'
    return false
  endif
  return true
enddef

# The original line was already compared in full. A clipped preview must
# also be an exact UTF-8 slice containing the first hit's starting byte.
def GrepPreview(row: dict<any>, text: string): bool
  if empty(row.text)
    return false
  endif
  if !has_key(row.user_data, 'excerpt_start')
    return stridx(text, row.text) == 0
  endif
  var start = row.user_data.excerpt_start
  if type(start) != v:t_number || start < 0 || start >= row.col
    return false
  endif
  var stop = start + strlen(row.text)
  return stop >= row.col && stop <= strlen(text)
    && strpart(text, start, strlen(row.text)) ==# row.text
    && byteidxcomp(text, charidx(text, start, true)) == start
    && (stop == strlen(text) || byteidxcomp(text, charidx(text, stop, true)) == stop)
enddef

# :vimgrep stores one range per entry and the complete source line as
# text. Vimrc grep stores every submatch on a line together. Diagnostic
# text is a message, so require both the source line and its buffer tick.
def ResultSpans(row: dict<any>, text: string): list<any>
  if !row.valid || row.vcol || !empty(row.pattern) || row.end_lnum != row.lnum
      || row.col < 1 || row.end_col <= row.col || row.end_col > strlen(text) + 1
    return []
  endif
  if !has_key(row, 'user_data')
    return row.text ==# text ? [[row.col - 1, row.end_col - 1]] : []
  endif
  # Never fall back to a single native range for malformed or truncated
  # metadata. In particular, SimpleMulti exports require FromLoclist().
  var data = row.user_data
  if type(data) != v:t_dict || has_key(data, 'simplemulti')
      || type(get(data, 'truncated', false)) != v:t_bool || get(data, 'truncated', false)
      || type(get(data, 'line', 0)) != v:t_string || data.line !=# text
      || type(get(data, 'matches', 0)) != v:t_list || empty(data.matches)
    return []
  endif
  if has_key(data, 'vimrc_diagnostic')
    if type(data.vimrc_diagnostic) != v:t_bool || !data.vimrc_diagnostic
        || has_key(data, 'vimrc_grep') || has_key(data, 'excerpt_start')
        || type(get(data, 'tick', '')) != v:t_number
        || data.tick != b:changedtick || len(data.matches) != 1
      return []
    endif
  elseif type(get(data, 'vimrc_grep', 0)) != v:t_bool || !data.vimrc_grep
      || !GrepPreview(row, text)
    return []
  endif
  return data.matches
enddef

# Explicitly import only rows for the current buffer. Filtering may have
# changed the title, ordering and context, so validate each retained row.
export def FromQuickfix(location: bool = false, query: string = '',
    first: number = 1, last: number = line('$')): bool
  if &l:readonly || !&l:modifiable || &l:buftype ==# 'quickfix'
    echo '[SimpleMulti] Run this command in the editable source buffer'
    return false
  endif
  if first < 1 || last < first || last > line('$')
      || (!empty(query) && !SingleLinePattern(query))
    return false
  endif
  var pattern = empty(query) ? '' : SearchFlags(query)
  var fields = {items: 0, idx: 0}
  var info = location ? getloclist(0, fields) : getqflist(fields)
  var buf = bufnr()
  var cap = MaximumSelections()
  # Preserve each entry's original position while grouping one line's
  # submatches at a time. Do not build a range table for the entire list.
  var groups: dict<list<number>> = {}
  var index = 0
  for row in info.items
    index += 1
    if row.bufnr != buf
      continue
    endif
    if row.lnum < 1 || row.lnum > line('$')
      echo $'[SimpleMulti] Invalid line number in result {index}'
      return false
    endif
    if row.lnum < first || row.lnum > last
      continue
    endif
    if !has_key(groups, row.lnum)
      groups[row.lnum] = []
    endif
    add(groups[row.lnum], index)
  endfor
  var selected: list<dict<any>> = []
  for [key, indexes] in items(groups)
    var lnum = str2nr(key)
    var text = getline(lnum)
    var ranges: list<dict<any>> = []
    for result in indexes
      var row = info.items[result - 1]
      var spans = ResultSpans(row, text)
      if empty(spans)
        echo $'[SimpleMulti] Result {result} is stale, truncated or lacks an exact single-line range'
        return false
      endif
      if empty(pattern) && len(spans) > cap - len(selected) - len(ranges)
        echo '[SimpleMulti] Too many matches. Narrow the pattern or line range'
        return false
      endif
      var first_span = true
      for span in spans
        if type(span) != v:t_list || len(span) != 2
            || type(span[0]) != v:t_number || type(span[1]) != v:t_number
            || span[0] < 0 || span[1] <= span[0] || span[1] > strlen(text)
            || (first_span && (row.col != span[0] + 1 || row.end_col != span[1] + 1))
          echo $'[SimpleMulti] Invalid byte range in result {result}'
          return false
        endif
        var item: dict<any> = {lnum: lnum, col: span[0] + 1, length: span[1] - span[0]}
        if result == info.idx
          item.current_result = true
        endif
        add(ranges, item)
        first_span = false
      endfor
    endfor
    try
      if !CheckRanges(FileOrder(ranges), [], pattern, selected, cap)
        return false
      endif
    catch /^Vim/
      echo '[SimpleMulti] ' .. v:exception
      return false
    endtry
  endfor
  if empty(selected)
    echo '[SimpleMulti] No matching results in this buffer'
    return false
  endif
  return ActivateRanges(FileOrder(selected), {})
enddef

const NAME_STYLES = ['snake', 'camel', 'pascal', 'kebab', 'constant']
const TRANSFORMS = ['upper', 'lower', 'swapcase', 'sort', 'reverse'] + NAME_STYLES

export def CompleteTransform(lead: string, _line: string, _pos: number): list<string>
  return filter(copy(TRANSFORMS), (_, name) => stridx(name, lead) == 0)
enddef

def SwapCase(match: list<string>): string
  var upper = toupper(match[0])
  return match[0] ==# upper ? tolower(match[0]) : upper
enddef

# Keep digits on the preceding word. An upper-case run splits before its
# last capital only when a lower-case letter follows (HTTPServer).
def StartsWord(previous: string, current: string, following: string): bool
  if current ==# 'digit'
    return false
  elseif previous ==# 'script' || current ==# 'script'
    return previous !=# current
  endif
  return current ==# 'upper'
    && (previous !=# 'upper' || following !=# toupper(following))
enddef

def NameWords(text: string): list<string>
  # Avoid allocating a Vim list of every character for ASCII identifiers.
  # Match the same two boundaries as StartsWord(): HTTP|Server, api2|URL.
  if text !~# '\m[^A-Za-z0-9_ \t-]'
    var marked = substitute(text, '\C\m\u\zs\u\ze\l', '_\0', 'g')
    marked = substitute(marked, '\C\m[a-z0-9]\zs\u', '_\0', 'g')
    return split(marked, '\m[_ \t-]\+')
  endif
  var words: list<string> = []
  var chars = split(text, '\zs')
  var first = 0
  var previous = ''
  for i in range(len(chars))
    var c = chars[i]
    if stridx("_- \t", c) >= 0
      if i > first
        add(words, join(chars[first : i - 1], ''))
      endif
      first = i + 1
      previous = ''
      continue
    endif
    var current: string
    if c !=# tolower(c)
      current = 'upper'
    elseif c !=# toupper(c)
      current = 'lower'
    elseif c =~# '\d'
      current = 'digit'
    elseif char2nr(c) >= 128 && charclass(c) > 3
      # Keep Chinese and similar runs together, separate from Latin words.
      current = 'script'
    elseif char2nr(c) >= 128 && charclass(c) == 2
      # A word character can lack a one-to-one upper-case mapping, e.g. ß.
      current = 'lower'
    else
      return []
    endif

    if i > first && StartsWord(previous, current, get(chars, i + 1, ''))
      add(words, join(chars[first : i - 1], ''))
      first = i
    endif
    previous = current
  endfor
  if first < len(chars)
    add(words, join(chars[first :], ''))
  endif
  return words
enddef

def ConvertName(text: string, kind: string): string
  # Leading underscores can be semantically significant, e.g. __init__.
  var core = trim(text, "_- \t")
  var words = NameWords(core)
  if empty(words)
    return ''
  endif
  var start = stridx(text, core)
  var converted: string
  if kind ==# 'constant'
    converted = toupper(join(words, '_'))
  elseif kind ==# 'snake' || kind ==# 'kebab'
    converted = tolower(join(words, kind ==# 'snake' ? '_' : '-'))
  else
    map(words, (i, word) => i == 0 && kind ==# 'camel' ? tolower(word)
      : toupper(strcharpart(word, 0, 1)) .. tolower(strcharpart(word, 1)))
    converted = join(words, '')
  endif
  return strpart(text, 0, start) .. converted .. strpart(text, start + strlen(core))
enddef

export def CompleteOrder(lead: string, cmdline: string, pos: number): list<string>
  var prefix = strpart(cmdline, 0, pos - strlen(lead))
  var choices: list<string> = []
  if prefix =~# '\mSimpleMulti\%(Sort\|Unique\|Repeated\)Rows!\=\s\+$'
    if prefix =~# '\mSimpleMultiSortRows!\=\s\+$'
      choices = ['natural']
    endif
    extend(choices, ColumnChoices(lead))
  elseif prefix =~# '\mSimpleMultiSortRows!\=\s\+[+-]\=0*[1-9]\d*\s\+$'
    choices = ['natural']
  elseif prefix =~# '\mSimpleMultiSort!\=\s\+$'
    choices = ['line', 'natural']
  elseif prefix =~# '\mSimpleMultiSort!\=\s\+line\s\+$'
    choices = ['natural']
  elseif prefix =~# '\mSimpleMulti\%(Reverse\|Rotate\)\s\+$'
    choices = ['line']
  endif
  return filter(choices, (_, name) => stridx(name, lead) == 0)
enddef

# Check eligibility without copying text or changing selection order.
# Wrapped selections on one line need not be adjacent in the session.
def OrderState(per_line: bool): dict<any>
  var state = EditableState()
  if empty(state) || len(state.items) < 2
    return {}
  endif
  var paired = !per_line
  var seen: dict<bool> = {}
  for item in state.items
    if item.length == 0
      return {}
    endif
    if !paired
      var key = string(item.lnum)
      paired = has_key(seen, key)
      seen[key] = true
    endif
  endfor
  return paired ? state : {}
enddef

export def CanReorder(per_line: bool = false): bool
  return !empty(OrderState(per_line))
enddef

const FIELD_LIMIT = 10000
const FIELD_BYTES = 1024 * 1024

# The live list can wrap around the buffer or contain out-of-order fields
# on one line. Count by line without reading text or sorting for the menu.
def GridShape(state: dict<any>): list<number>
  if empty(state) || len(state.items) < 4 || len(state.items) > FIELD_LIMIT
    return []
  endif
  var counts: dict<number> = {}
  for item in state.items
    if item.length <= 0
      return []
    endif
    counts[item.lnum] = get(counts, item.lnum, 0) + 1
  endfor
  var rows = len(counts)
  var cols = len(state.items) / rows
  if rows < 2 || cols < 2 || len(state.items) % rows != 0
    return []
  endif
  for count in values(counts)
    if count != cols
      return []
    endif
  endfor
  return [rows, cols]
enddef

export def CanTranspose(): bool
  return !empty(GridShape(EditableState()))
enddef

export def CanSortRows(): bool
  return !empty(GridShape(EditableState()))
enddef

export def CanUniqueRows(): bool
  return !empty(GridShape(EditableState()))
enddef

export def CanSliceRows(): bool
  return !empty(GridShape(EditableState()))
enddef

export def CanCountRows(): bool
  return !empty(GridShape(EditableState()))
enddef

export def CanRepeatedRows(): bool
  return CanCountRows()
enddef

# Charge each participating line once, including unselected text.
def EditableGrid(column: number = 1): dict<any>
  var state = EditableState()
  if empty(state)
    return {}
  endif
  var shape = GridShape(state)
  if empty(shape)
    echo len(state.items) > FIELD_LIMIT ? '[SimpleMulti] Select at most 10000 fields'
      : '[SimpleMulti] Select equal numbers of fields on multiple lines (at least 2 by 2)'
    return {}
  endif
  var [rows, cols] = shape
  if column == 0 || column > cols || column < -cols
    echo $'[SimpleMulti] Choose a selected column from 1 to {cols} or -1 to -{cols}'
    return {}
  endif
  var ordered = FileOrder(state.items)
  var fields = SelectedText(ordered, false, {}, FIELD_BYTES)
  if empty(fields)
    echo '[SimpleMulti] Selected lines exceed 1 MiB'
    return {}
  endif
  if state.kind !=# 'ranges' && !CheckRanges(ordered)
    return {}
  endif
  return {rows: rows, cols: cols, key: column < 0 ? cols + column : column - 1,
    ordered: ordered, fields: fields, state: state}
enddef

export def Transpose(inverse: bool = false): bool
  var grid = EditableGrid()
  if empty(grid)
    return false
  endif
  # Read down the columns, leaving every physical slot in place. The
  # inverse reads the same flat list with the two dimensions exchanged.
  var stride = inverse ? grid.rows : grid.cols
  var result: list<string> = []
  for col in range(stride)
    var index = col
    while index < len(grid.fields)
      add(result, grid.fields[index])
      index += stride
    endwhile
  endfor
  return result !=# grid.fields && Apply(grid.ordered, 'grid', result)
enddef

export def SortRows(args: string = '', descending: bool = false): bool
  var args_list = split(args, '\m[ \t]\+')
  var natural = get(args_list, -1, '') ==# 'natural'
  if natural
    remove(args_list, -1)
  endif
  var parsed = empty(args_list) ? [1] : simpleslice#Decimal(args_list[0])
  if len(args_list) > 1 || empty(parsed)
    echo '[SimpleMulti] Expected [column] [natural]'
    return false
  endif
  var grid = EditableGrid(parsed[0])
  if empty(grid)
    return false
  endif
  var result = SortedFields(grid.fields, grid.cols, grid.key, natural, descending)
  return result !=# grid.fields && Apply(grid.ordered, 'grid', result)
enddef

# Prefix each value with its byte length. A field can contain any separator
# and adjacent fields such as ["a", "bc"] and ["ab", "c"] must stay distinct.
def RowKey(fields: list<string>, start: number, cols: number): string
  var parts: list<string> = []
  for i in range(start, start + cols - 1)
    var value = fields[i]
    add(parts, strlen(value) .. ':' .. value)
  endfor
  return join(parts, '')
enddef

def KeyedGrid(args: string): dict<any>
  var column = trim(args, " \t")
  var parsed = column ==# '' ? [1] : simpleslice#Decimal(column)
  if empty(parsed)
    echo '[SimpleMulti] Expected a selected column or no argument'
    return {}
  endif
  var grid = EditableGrid(parsed[0])
  if empty(grid)
    return {}
  endif
  var keys: list<string> = []
  for row in range(grid.rows)
    var start = row * grid.cols
    add(keys, column ==# '' ? RowKey(grid.fields, start, grid.cols) : grid.fields[start + grid.key])
  endfor
  grid.keys = keys
  return grid
enddef

export def SliceRows(args: string, invert: bool = false): bool
  var fields = split(args, '\m[ \t]\+')
  var bounds = len(fields) <= 2 ? simpleslice#Parse(get(fields, 0, '')) : []
  if empty(bounds)
    echo '[SimpleMulti] Expected odd, even, index or start:end[:step] followed by an optional column'
    return false
  endif
  var grid = KeyedGrid(get(fields, 1, ''))
  if empty(grid)
    return false
  endif
  var mask = simpleslice#Select(grid.keys, bounds, invert)
  return RefineMask(grid.state, grid.ordered, mask, grid.cols)
enddef

export def CountRows(args: string, invert: bool = false): bool
  var fields = split(args, '\m[ \t]\+')
  var bounds = len(fields) <= 2 ? simpleslice#ParseCount(get(fields, 0, '')) : []
  if empty(bounds)
    echo COUNT_SYNTAX .. ' [column]'
    return false
  endif
  var grid = KeyedGrid(get(fields, 1, ''))
  if empty(grid)
    return false
  endif
  var mask = simpleslice#SelectCount(grid.keys, bounds, invert)
  return RefineMask(grid.state, grid.ordered, mask, grid.cols)
enddef

export def RepeatedRows(args: string = '', invert: bool = false): bool
  return CountRows('2: ' .. args, invert)
enddef

export def UniqueRows(args: string = '', last: bool = false): bool
  var grid = KeyedGrid(args)
  if empty(grid)
    return false
  endif
  # Scan backwards for the last occurrence. Reverse only the retained
  # row offsets so fields within a record always stay in file order.
  var seen: dict<bool> = {}
  var starts: list<number> = []
  for row in range(grid.rows)
    var index = last ? grid.rows - row - 1 : row
    var key = grid.keys[index]
    if !has_key(seen, key)
      seen[key] = true
      add(starts, index * grid.cols)
    endif
  endfor
  if last
    reverse(starts)
  endif
  var kept: list<dict<any>> = []
  for start in starts
    extend(kept, grid.ordered[start : start + grid.cols - 1])
  endfor
  return Refine(grid.state, kept, grid.state.items[grid.state.primary])
enddef

# Matching columns belong to physical lines, not the potentially wrapped
# order of the selection session. Eligibility needs no sorting or text.
export def CanAlign(): bool
  var state = EditableState()
  if empty(state) || len(state.items) < 2 || len(state.items) > FIELD_LIMIT
    return false
  endif
  var first = state.items[0].lnum
  var multiple = false
  for item in state.items
    if item.length <= 0
      return false
    endif
    if item.lnum != first
      multiple = true
    endif
  endfor
  return multiple
enddef

# With a tab inside the field, the end moves in steps as we insert spaces.
# Find the first possible start and refuse a jump past the target.
def TabPadding(text: string, start: number, target: number): number
  var low = start
  var high = target
  while low < high
    var mid = (low + high) / 2
    if mid + strdisplaywidth(text, mid) < target
      low = mid + 1
    else
      high = mid
    endif
  endwhile
  return low + strdisplaywidth(text, low) == target ? low - start : -1
enddef

const ALIGN_CELLS = 4096

def Alignment(ordered: list<dict<any>>, right: bool): list<string>
  # Store disjoint segments by field number. For left alignment measure
  # start-to-start (the previous field plus its following gap). For right
  # alignment measure end-to-end, keeping the field itself separate.
  var columns: list<list<dict<any>>> = []
  var i = 0
  var remaining = FIELD_BYTES
  while i < len(ordered)
    var stop = GroupEnd(ordered, i, true)
    var before = getline(ordered[i].lnum)
    remaining -= strlen(before)
    if remaining < 0
      echo '[SimpleMulti] Alignment exceeds 1 MiB of source lines'
      return []
    endif
    var text = strlen(before) > FIELD_WINDOW * 2 ? '' : before
    var limit = strlen(text)
    var from = 0
    var offset = 0
    var field = 0
    while i < stop
      var item = ordered[i]
      var start = item.col - 1
      if field == len(columns)
        add(columns, [])
      endif
      if start + item.length > limit
        from = offset
        text = strpart(before, from, max([FIELD_WINDOW, start + item.length - from]))
        limit = from + strlen(text)
      endif
      var gap = strpart(text, offset - from, start - offset)
      var value = right ? strpart(text, start - from, item.length) : ''
      add(columns[field], {index: i, gap: gap, value: value})
      offset = right ? start + item.length : start
      field += 1
      i += 1
    endwhile
  endwhile

  var spaces = repeat([''], len(ordered))
  var base = 0
  var budget = FIELD_BYTES
  for slots in columns
    # Once a field has no peer, no subsequent field can have one either.
    if len(slots) < 2
      break
    endif
    var target = 0
    for slot in slots
      # Account for tabs at their NEW columns after all earlier padding.
      slot.start = base + strdisplaywidth(slot.gap, base)
      slot.edge = right ? slot.start + strdisplaywidth(slot.value, slot.start) : slot.start
      target = max([target, slot.edge])
    endfor
    if target > ALIGN_CELLS
      echo '[SimpleMulti] Alignment exceeds 4096 display cells'
      return []
    endif
    for slot in slots
      var pad = target - slot.edge
      if pad <= 0
        continue
      endif
      if right && stridx(slot.value, "\t") >= 0
        pad = TabPadding(slot.value, slot.start, target)
        if pad < 0
          echo '[SimpleMulti] A tab inside a selection skips the target end column'
          return []
        endif
      endif
      budget -= pad
      if budget < 0
        echo '[SimpleMulti] Alignment exceeds 1 MiB of padding'
        return []
      endif
      spaces[slot.index] = repeat(' ', pad)
    endfor
    base = target
  endfor
  return budget == FIELD_BYTES ? [] : spaces
enddef

export def Align(end_align: bool = false): bool
  if !CanAlign()
    return false
  endif
  var state = State()
  var ordered = FileOrder(state.items)
  # At a soft wrap Vim may count a wide character as three cells, or
  # include 'showbreak'. File formatting must survive a window resize.
  var wrapped = &l:wrap
  var spaces: list<string>
  try
    if wrapped
      noautocmd &l:wrap = false
    endif
    spaces = Alignment(ordered, end_align)
  finally
    if wrapped
      noautocmd &l:wrap = true
    endif
  endtry
  if empty(spaces) || (state.kind !=# 'ranges' && !CheckRanges(ordered))
    return false
  endif
  return Apply(ordered, 'align', spaces)
enddef

# Prefix each decimal run with its significant digit count. Ten bytes
# cover Vim's maximum line length. The actual digits are never converted
# to a Vim integer, and the original spelling stays in the selected text.
def DecimalKey(run: string): string
  var digits = trim(run, '0', 1)
  return printf('%010d', strlen(digits)) .. digits
enddef

def NaturalDigits(hit: list<string>): string
  if strlen(hit[0]) == strchars(hit[0])
    return DecimalKey(hit[0])
  endif
  # Vim can include composing marks in [0-9]\+, e.g. a keycap emoji
  # followed by more digits. Keep those marks between the decimal runs.
  var codes = str2list(hit[0])
  var parts: list<string> = []
  var start = 0
  for i in range(len(codes) + 1)
    if i == len(codes) || codes[i] >= 128
      if i > start
        add(parts, DecimalKey(list2str(codes[start : i - 1])))
      endif
      if i < len(codes)
        add(parts, nr2char(codes[i]))
      endif
      start = i + 1
    endif
  endfor
  return join(parts, '')
enddef

def OrderGroup(group: list<string>, kind: string, descending: bool, shift: number): list<string>
  var size = len(group)
  if size < 2
    return group
  elseif kind ==# 'reverse'
    return reverse(group)
  elseif kind ==# 'rotate'
    # Reduce before adding to handle both signed integer extremes.
    var right = (shift % size + size) % size
    return right == 0 ? group : group[size - right :] + group[: size - right - 1]
  elseif kind ==# 'sort' && !descending
    return sort(group)
  endif
  return SortedFields(group, 1, 0, kind ==# 'natural', descending)
enddef

# Group whole records by one selected field. Single-value sorts are the
# same operation with stride one. Reverse only the distinct keys, keeping
# equal records (including file2 and file002) in their original order.
def SortedFields(fields: list<string>, stride: number, column: number,
    natural: bool, descending: bool): list<string>
  var groups: dict<list<string>> = {}
  for start in range(0, len(fields) - 1, stride)
    var text = fields[start + column]
    var key = natural ? substitute(text, '\m[0-9]\+', NaturalDigits, 'g') : text
    if !has_key(groups, key)
      groups[key] = []
    endif
    if stride == 1
      add(groups[key], text)
    else
      extend(groups[key], fields[start : start + stride - 1])
    endif
  endfor
  var sorted = sort(keys(groups))
  if descending
    reverse(sorted)
  endif
  var result: list<string> = []
  for key in sorted
    extend(result, groups[key])
  endfor
  return result
enddef

def Reorder(kind: string, args: string, descending: bool = false): bool
  var fields = split(args, '\m[ \t]\+')
  var per_line = get(fields, 0, '') ==# 'line'
  if per_line
    remove(fields, 0)
  endif
  var mode = kind
  var shift = 1
  if kind ==# 'sort' && fields ==# ['natural']
    mode = 'natural'
  elseif kind ==# 'rotate' && !empty(fields)
    var parsed = len(fields) == 1 ? simpleslice#Decimal(fields[0]) : []
    if empty(parsed)
      echo '[SimpleMulti] Expected [line] [signed decimal count]'
      return false
    endif
    shift = parsed[0]
  elseif !empty(fields)
    echo kind ==# 'sort' ? '[SimpleMulti] Expected [line] [natural]' : '[SimpleMulti] Expected [line]'
    return false
  endif
  var state = OrderState(per_line)
  if empty(state) || shift == 0
    return false
  endif
  var ordered = FileOrder(state.items)
  var values = SelectedText(ordered)
  var result: list<string> = []
  var start = 0
  while start < len(ordered)
    var stop = GroupEnd(ordered, start, per_line)
    extend(result, OrderGroup(values[start : stop - 1], mode, descending, shift))
    start = stop
  endwhile
  # Moving adjacent selections can leave a line identical, for example
  # swapping "a" and "aa". Keep those sessions available for another edit.
  return result !=# values && Apply(ordered, 'replace', result)
enddef

export def Sort(args: string = '', descending: bool = false): bool
  return Reorder('sort', args, descending)
enddef

export def Reverse(args: string = ''): bool
  return Reorder('reverse', args)
enddef

export def Rotate(args: string = ''): bool
  return Reorder('rotate', args)
enddef

export def Transform(kind: string): bool
  if kind ==# 'sort' || kind ==# 'reverse'
    return Reorder(kind, '')
  endif
  var state = LiveState(bufnr())
  if empty(state) || !&l:modifiable || &l:readonly
    return false
  endif
  var ordered = FileOrder(state.items)
  var values = SelectedText(ordered)
  if empty(values)
    echo '[SimpleMulti] Transform requires text selections'
    return false
  endif
  var result: list<string>
  if kind ==# 'upper'
    result = mapnew(values, (_, text) => toupper(text))
  elseif kind ==# 'lower'
    result = mapnew(values, (_, text) => tolower(text))
  elseif kind ==# 'swapcase'
    result = mapnew(values, (_, text) => substitute(text, '\m.', SwapCase, 'g'))
  elseif index(NAME_STYLES, kind) >= 0
    # A symbol search often selects the same identifier hundreds of times.
    # Validate all distinct names before the first buffer change.
    var converted: dict<string> = {}
    for text in values
      if !has_key(converted, text)
        var name = ConvertName(text, kind)
        if empty(name)
          echo '[SimpleMulti] Select names with words separated by spaces, tabs, underscores or hyphens'
          return false
        endif
        converted[text] = name
      endif
      add(result, converted[text])
    endfor
  else
    echo '[SimpleMulti] Choose ' .. join(TRANSFORMS, ', ')
    return false
  endif
  if result ==# values
    return false
  endif
  return Apply(ordered, 'replace', result)
enddef

# Keep the fields as data, never as an Ex command. A backslash and the
# character after it form a pair, so only an unescaped delimiter ends a field.
def SubstituteArgs(args: string): list<string>
  if args !~# '\m^[/#@]' || args =~# '\m[\r\n]'
    return []
  endif
  var delimiter = args[0]
  var field = '\(\%([^' .. delimiter .. '\\]\|\\.\)*\)' .. delimiter
  var parts = matchlist(args, '\m\C^' .. delimiter .. field .. field .. '\([giI]*\)$')
  if empty(parts) || parts[1] ==# '' || parts[3] !~# '\m^\%(g\=[iI]\=\|[iI]g\)$'
    return []
  endif
  var pattern = substitute(parts[1], '\\' .. delimiter, delimiter, 'g')
  var replacement = substitute(parts[2], '\\' .. delimiter, delimiter, 'g')
  # substitute() evaluates an expression for a leading \=. It also turns
  # \r and \n into control characters. Keep literal \\r and \\n usable.
  if stridx(replacement, '\=') == 0 || substitute(replacement, '\\\\', '', 'g') =~# '\m\\[rn]'
    return []
  endif
  return [pattern, replacement, parts[3]]
enddef

export def Substitute(args: string): bool
  var state = EditableState()
  if empty(state)
    return false
  endif
  var parts = SubstituteArgs(args)
  if empty(parts)
    echo '[SimpleMulti] Expected /pattern/replacement/[giI] without expressions or line breaks'
    return false
  endif
  var [query, replacement, flags] = parts
  if !SingleLinePattern(query)
    return false
  endif
  var ordered = FileOrder(state.items)
  var values = SelectedText(ordered)
  if empty(values)
    echo '[SimpleMulti] Substitute requires text selections'
    return false
  endif
  var pattern = SearchFlags(query, flags !~# '[iI]')
  var saved_case = &ignorecase
  var ignore = flags =~# 'i' ? true : flags =~# 'I' ? false : saved_case
  var global = flags =~# 'g' ? 'g' : ''
  # Work on detached strings so ^, $, captures and the first match are
  # local to each selection. Validate the entire batch before editing.
  var converted: dict<string> = {}
  try
    # Set only the default for substitute(). Vim can then distinguish
    # explicit \C and \c atoms from literal text inside a character class.
    if ignore != saved_case
      noautocmd &ignorecase = ignore
    endif
    for i in range(len(values))
      var text = values[i]
      if !has_key(converted, text)
        var result = substitute(text, pattern, replacement, global)
        if result =~# '\m[\r\n]'
          echo '[SimpleMulti] Use single-line text'
          return false
        endif
        converted[text] = result
      endif
      values[i] = converted[text]
    endfor
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  finally
    if ignore != saved_case
      noautocmd &ignorecase = saved_case
    endif
  endtry
  return Apply(ordered, 'replace', values)
enddef

export def Yank(name: string = '')
  if name ==# '+' && !has('clipboard_working') && exists('*simpleclipboard#CopySelections')
    simpleclipboard#CopySelections()
    return
  endif
  var reg = Register(name)
  if reg ==# '' || empty(ActionState().items)
    return
  endif
  var rows = SelectionTexts()
  if empty(rows)
    echo '[SimpleMulti] A cursor has no text to yank'
    return
  endif
  setreg(reg, rows, 'V')
enddef

def PasteRows(state: dict<any>, rows: list<string>)
  if empty(rows) || rows == [''] || (len(rows) != 1 && len(rows) != len(state.items))
      || match(rows, '\n') >= 0
    echo $'[SimpleMulti] Expected one line or {len(state.items)} lines'
    return
  endif
  Apply(FileOrder(state.items), 'replace', rows, true)
enddef

def ClipboardReady(request: dict<any>, ok: bool, text: string)
  if request.id != s_paste_id || win_getid() != request.win || bufnr() != request.buf
      || b:changedtick != request.tick || getcurpos()[1 : 2] != request.pos
      || !&l:modifiable || &l:readonly || getcmdtype() !=# ''
      || index(['n', 'c', 'ce', 'cv'], mode(1)) < 0
      || get(b:, 'simplemulti_state', {}) isnot request.state
    return
  endif
  s_paste_id += 1
  if !ok
    echo '[SimpleMulti] Clipboard read failed. Check :SimpleCopyStatus'
    return
  endif
  # A trailing line terminator is not another selection. Preserve internal
  # empty lines, spaces and UTF-8 bytes when distributing a multi-line paste.
  var rows = split(text, '\r\?\n\|\r', true)
  if !empty(rows) && rows[-1] ==# ''
    remove(rows, -1)
  endif
  PasteRows(request.state, rows)
enddef

export def Paste(name: string = '')
  s_paste_id += 1
  var state = ActionState()
  if empty(state.items) || !&l:modifiable || &l:readonly
    return
  endif
  if (name ==# '+' || name ==# '*') && !has('clipboard_working') && exists('*simpleclipboard#PasteText')
    var request = {id: s_paste_id, win: win_getid(), buf: bufnr(), tick: b:changedtick,
      pos: getcurpos()[1 : 2], state: state}
    simpleclipboard#PasteText((ok, text) => ClipboardReady(request, ok, text),
      name ==# '+' ? 'clipboard' : 'primary')
    return
  endif
  var reg = Register(name)
  if reg !=# ''
    PasteRows(state, getreg(reg, true, true))
  endif
enddef

# Preserve the actual text of each selection, including heterogeneous
# provider ranges and empty vertical cursors. Both sides share one edit.
export def Surround(left: string, right: string): bool
  var state = ActionState()
  if empty(state.items) || !&l:modifiable || &l:readonly
      || left ==# '' || right ==# '' || left =~# '[\r\n]' || right =~# '[\r\n]'
    return false
  endif
  return Apply(FileOrder(state.items), 'surround', [left, right])
enddef

# input() runs timers. Recheck the same buffer, text and selection after
# leaving the prompt, even if a different session chose identical ranges.
def PromptValue(kind: string, state: dict<any>, Planner: func): string
  var origin = bufnr()
  var tick = b:changedtick
  var revision = get(b:, 'simplemulti_revision', 0)
  var selected = deepcopy(state.items)
  var value = simplemulti#preview#Prompt(kind, state, selected, Planner)
  if empty(value) || bufnr() != origin || b:changedtick != tick
      || get(b:, 'simplemulti_revision', 0) != revision
      || get(b:, 'simplemulti_state', {}) isnot state || state.items != selected
      || !&l:modifiable || &l:readonly
    return ''
  endif
  return value
enddef

export def Edit(kind: string, argument: string)
  var state = ActionState()
  if !&l:modifiable || &l:readonly || empty(state.items)
      || index(['replace', 'replace!', 'insert', 'append', 'delete'], kind) < 0
    return
  endif
  var value = argument
  if empty(value) && kind !=# 'delete'
    value = PromptValue(kind, state, Plan)
    # input() returns an empty string for Escape as well as an empty answer.
    # Neither is permission to replace every selection with nothing. Keep the
    # session intact so the user can retry; Delete is the explicit erase path.
    if empty(value)
      return
    endif
  endif
  if stridx(value, "\n") >= 0
    echo '[SimpleMulti] Use single-line text'
    return
  endif
  Apply(FileOrder(state.items), kind, [value], kind !=# 'replace!')
enddef

export def Clear()
  var retired_properties = false
  if exists('b:simplemulti_state')
    var previous = State()
    if previous.changedtick != b:changedtick
      ForgetHistory(bufnr())
    elseif !empty(previous.items)
      Remember()
    endif
    retired_properties = !empty(previous.items) || previous.painted[0] > 0
    b:simplemulti_state = EmptyState()
  endif
  # Buffer variables are not part of the undo tree, but text properties are.
  # Remember the undo sequence whose properties we are retiring so that an
  # undo to an older state can remove them again without paying a whole-buffer
  # property sweep after every unrelated edit for the rest of the session.
  if retired_properties
    b:simplemulti_retired_seq = get(undotree(), 'seq_cur', 0)
  endif
  # Dropping the cached scan here is not what keeps it correct -- the bufnr,
  # word and changedtick in its key do that -- it just stops a finished session
  # from holding its thousand-item list until the next word is picked.
  s_cache = {}
  # The one sweep that stays whole-buffer.  Refresh() only clears the range it
  # painted, so this is where a property that outlived its bookkeeping goes.
  prop_remove({type: 'SimpleMultiSelection', all: true}, 1, line('$'))
  prop_remove({type: 'SimpleMultiPrimary', all: true}, 1, line('$'))
  if retired_properties
    Changed()
  endif
  redraw
enddef

export def Invalidate()
  if s_applying || !exists('b:simplemulti_state')
    return
  endif
  var state = State()
  if state.changedtick == b:changedtick
    return
  endif
  ForgetHistory(bufnr())
  ForgetResult(bufnr())
  if !empty(state.items)
    Clear()
    return
  endif

  # Clear() deliberately forgets the selection state.  Undo may nevertheless
  # restore the corresponding text properties from an older undo entry.  The
  # sequence fence identifies precisely those older states; ordinary edits on
  # top of the cleared state take the cheap path and only advance changedtick.
  state.changedtick = b:changedtick
  var retired_seq = get(b:, 'simplemulti_retired_seq', -1)
  if type(retired_seq) == v:t_number
      && retired_seq >= 0
      && get(undotree(), 'seq_cur', retired_seq) < retired_seq
    prop_remove({type: 'SimpleMultiSelection', all: true}, 1, line('$'))
    prop_remove({type: 'SimpleMultiPrimary', all: true}, 1, line('$'))
    state.painted = [0, 0]
    state.painted_tick = b:changedtick
    redraw
  endif
enddef

export def GetState(): dict<any>
  return deepcopy(State())
enddef

export def OnWipe(buf: number)
  ForgetHistory(buf)
  ForgetResult(buf)
  if get(s_cache, 'bufnr', -1) == buf
    s_cache = {}
  endif
enddef

export def Health()
  var state = State()
  echomsg 'SimpleMulti health'
  echomsg $'  textprop: {has("textprop") ? "yes" : "no"}'
  echomsg $'  selections: {len(state.items)}'
  echomsg $'  cap: {MaximumSelections()}'
enddef
