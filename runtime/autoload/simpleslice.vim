vim9script

export def Decimal(field: string): list<number>
  if field !~# '\m^[+-]\=\d\+$'
    return []
  endif
  # str2nr() clamps out-of-range values, including the magnitude of
  # v:numbermin. Round-trip normalized decimal text before using it.
  var digits = trim(field, '+-0', 1)
  var decimal = empty(digits) ? '0' : (field[0] ==# '-' ? '-' : '') .. digits
  var value = decimal ==# string(v:numbermin) ? v:numbermin : str2nr(decimal, 10)
  return string(value) ==# decimal ? [value] : []
enddef

# A size selects whole groups, never a position within a group. Only
# positive decimal endpoints make sense, including in open-ended ranges.
export def ParseCount(spec: string): list<number>
  if spec !~# '\m^[0-9:]\+$' || spec ==# ':'
    return []
  endif
  var fields = split(spec, ':', true)
  if len(fields) > 2
    return []
  endif
  var bounds = [1, v:numbermax]
  for [i, field] in items(fields)
    if !empty(field)
      var parsed = Decimal(field)
      if empty(parsed) || parsed[0] < 1
        return []
      endif
      bounds[i] = parsed[0]
    endif
  endfor
  if len(fields) == 1
    bounds[1] = bounds[0]
  endif
  return bounds[0] <= bounds[1] ? bounds : []
enddef

export def Frequencies(keys: list<string>): dict<number>
  var sizes: dict<number> = {}
  for key in keys
    sizes[key] = get(sizes, key, 0) + 1
  endfor
  return sizes
enddef

export def SelectCount(keys: list<string>, bounds: list<number>, invert: bool = false): list<bool>
  var [low, high] = bounds
  var sizes = Frequencies(keys)
  return mapnew(keys, (_, key) => (sizes[key] >= low && sizes[key] <= high) != invert)
enddef

# Inclusive, one-based endpoints. Resolve negative indices only after the
# group's size is known. A single index supplies both endpoints.
export def Parse(spec: string): list<number>
  if spec ==# ''
    return []
  endif
  if spec ==# 'odd' || spec ==# 'even'
    return [spec ==# 'odd' ? 1 : 2, -1, 2]
  endif
  var fields = split(spec, ':', true)
  if len(fields) == 1
    add(fields, spec)
  elseif len(fields) > 3 || (len(fields) == 3 && fields[2] ==# '')
    return []
  endif
  var bounds = [1, -1, 1]
  for [i, field] in items(fields)
    if field ==# ''
      continue
    endif
    var parsed = Decimal(field)
    if empty(parsed) || parsed[0] == 0
      return []
    endif
    bounds[i] = parsed[0]
  endfor
  var [first, last, step] = bounds
  if step < 1 || ((first < 0) == (last < 0) && first > last)
    return []
  endif
  return bounds
enddef

# Number occurrences in the supplied order, even for interleaved keys.
# A mask lets callers preserve the original rows, focus and metadata.
export def Select(keys: list<string>, bounds: list<number>, invert: bool = false): list<bool>
  var [first, last, step] = bounds
  var sizes: dict<number> = first < 0 || last < 0 ? Frequencies(keys) : {}
  var seen: dict<number> = {}
  var mask: list<bool> = []
  for key in keys
    var pos = get(seen, key, 0) + 1
    seen[key] = pos
    # Clip the left endpoint before stepping. A negative single index
    # before the first row has a right endpoint below 1 and matches none.
    var low = first > 0 ? first : max([1, sizes[key] + first + 1])
    var high = last > 0 ? last : sizes[key] + last + 1
    add(mask, (pos >= low && pos <= high && (pos - low) % step == 0) != invert)
  endfor
  return mask
enddef
