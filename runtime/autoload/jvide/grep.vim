vim9script

# A quickfix preview is source text, without synthetic ellipses. The jump
# and selection ranges remain relative to the original line, not this slice.
export def Excerpt(text: string, at: number, data: dict<any>, limit: number = 256): string
  if limit < 1
    return ''
  endif
  if strlen(text) <= limit
    return text
  endif
  var part = strcharpart(text, 0, limit, true)
  var offset = 0
  var threshold = min([64, limit - 1])
  if at > threshold && strlen(part) < strlen(text)
    var pos = at >= strlen(text) ? strchars(text, true) : charidx(text, at)
    if pos > threshold
      var first = pos - min([8, threshold])
      part = strcharpart(text, first, limit, true)
      offset = byteidx(text, first)
    endif
  endif
  if strlen(part) > 4 * limit
    # A single glyph can contain arbitrarily many combining marks.
    # Fall back to counting codepoints to bound the size of the preview.
    var pos = at >= strlen(text) ? strchars(text) : charidx(text, at, true)
    var first = max([0, pos - min([8, threshold])])
    part = strcharpart(text, first, limit)
    offset = byteidxcomp(text, first)
  endif
  if offset > 0 && !get(data, 'truncated', false)
    data.excerpt_start = offset
  endif
  return part
enddef
