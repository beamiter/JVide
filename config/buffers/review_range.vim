vim9script

import '../core/terminal_location.vim' as Location

# Imported ranges refer to the file on disk. Even an unmodified buffer
# can lag behind a change made by another process.
export def Read(path: string, search: bool = false): dict<any>
  var unavailable = search ? '匹配行不可用' : '改动块不可用'
  if !g:VimrcLocalTerminal() || !Location.Readable(path)
    if search && !g:VimrcTerminalPath(path)
      return {error: '隐藏或受保护路径不支持批选，可按 Enter 打开', lines: []}
    endif
    return {error: unavailable, lines: []}
  endif
  var current = g:VimrcPreviewText(path)
  if !empty(current.error)
    return {error: unavailable, lines: []}
  elseif current.buf > 0 && getbufvar(current.buf, '&modified')
    return {error: '有未保存的修改', lines: []}
  endif
  if current.buf > 0
    try
      var disk = g:VimrcDiffFile(resolve(path)).text
      if disk !=# current.lines
        # Vim can detect a single final CR as a Mac line ending. rg
        # included that byte in its checksum. Only accept this specific
        # difference, never a different split into multiple physical rows.
        if len(current.lines) == 1 && getbufvar(current.buf, '&fileformat') ==# 'mac'
            && getbufvar(current.buf, '&endofline') && disk ==# [current.lines[0] .. "\r"]
          return {error: '', lines: current.lines, mac_eol: true}
        else
          return {error: '预览已变化', lines: []}
        endif
      endif
    catch
      return {error: unavailable, lines: []}
    endtry
  endif
  return {error: '', lines: current.lines}
enddef

# The launcher normalizes each worktree line with one trailing LF.
# A pure deletion points at a neighbor for navigation only.
export def Check(lines: list<string>, first: number, count: number, digest: string, search: bool,
    mac_eol: bool = false): string
  var label = search ? '匹配行' : '改动块'
  if count == 0
    return '纯删除，无可选行'
  elseif first < 1 || count < 0 || count > len(lines) - first + 1
    return label .. '已越界'
  endif
  var text = join(lines[first - 1 : first + count - 2], "\n") .. "\n"
  if digest ==# strpart(sha256(text), 0, 16)
    return ''
  endif
  if mac_eol && digest ==# strpart(sha256(lines[0] .. "\r\n"), 0, 16)
    return ''
  endif
  # Vim keeps CRs in mixed LF/CRLF files. Compare using the launcher's
  # normalized endings too, without changing the preview or copied rows.
  if stridx(text, "\r\n") >= 0 && digest ==# strpart(sha256(join(split(text, "\r\n", true), "\n")), 0, 16)
    return ''
  endif
  return label .. '已变化'
enddef
