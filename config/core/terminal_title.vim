vim9script

import './terminal_location.vim' as Location
import '../search/terminal_view.vim' as TerminalView

# A local shell advertises the host's title stack. Never use this capability
# in a nested terminal, or take over a user's title (including :set notitle).
def UserSet(option: string): bool
  # Explicit options have a second line identifying the source, even
  # when set to an empty value. Do not match localized message text.
  return len(split(execute('verbose set ' .. option .. '?'), "\n")) > 1
enddef

def PersonalTitle(): bool
  return &title || &icon || !empty(&titlestring) || !empty(&iconstring)
      || UserSet('title') || UserSet('titleold')
enddef

if !g:VimrcLocalTerminal() || &encoding !=# 'utf-8' || !empty(&termencoding) || PersonalTitle()
  finish
endif
for code in ['t_ST', 't_RT', 't_Si', 't_Ri', 't_ts', 't_fs']
  if UserSet(code)
    finish
  endif
endfor

# xterm terminfo saves both labels on alternate screen entry. Vim also
# pushes the window title then the icon and pops them in that same order.
# On hosts with one stack these cross. Use matching window-only pairs:
# the outer holds the original shell title, the inner covers :! and suspend.
# Aether's jterm-256color lacks both pairs. Leave custom termcodes alone.
const save = "\e[22;2t"
const restore = "\e[23;2t"
const enter = substitute(&t_ti, '\e\[22;0;0t', '', '')
const leave = substitute(&t_te, '\e\[23;0;0t', '', '')
if stridx(enter, "\e[?1049h") < 0 || stridx(leave, "\e[?1049l") < 0
    || (enter .. leave) =~# '\e\[2[23][;0-9]*t\|\e\]'
    || index(['', save], &t_ST) < 0 || index(['', restore], &t_RT) < 0
    || index(['', "\e[22;1t"], &t_Si) < 0 || index(['', "\e[23;1t"], &t_Ri) < 0
    || index(['', "\e]2;"], &t_ts) < 0 || index(['', "\x07", "\e\\"], &t_fs) < 0
  finish
endif
&t_ST = save
&t_RT = restore
&t_Si = ''
&t_Ri = ''
&t_ti = enter .. save
&t_te = restore .. leave

def FileLabel(path: string): string
  var name = fnamemodify(path, ':t')
  var points = str2list(name)
  return len(points) > 48 ? '…' .. list2str(points[-47 :]) : name
enddef

var active = true
var previous = ''
var source = ''
var resolved = ''
var source_modified = false
var label = ''
var watched = 0
var listener = 0
var pending = -1
var stale = true
var other_changes = false
var shell = false

def g:VimrcTerminalTitle(): bool
  return active && !&title && empty(&titlestring) && get(g:, 'jvide_terminal_title', true)
enddef

# An asynchronous edit can redraw a buffer after Vim has already entered
# SafeState. Listen only to the visible clean file, and leave textlock
# before refreshing. Recheck the active buffer and privacy at that point.
def Later(buf: number, _timer: number)
  pending = -1
  if active && !v:dying && bufnr() == buf && mode() ==# 'n'
    Refresh()
  endif
enddef

def Schedule(buf: number, ..._changes: list<any>)
  if active && pending < 0 && buf == bufnr() && !v:dying
    pending = timer_start(0, function(Later, [buf]))
  endif
enddef

def Watch(buf: number)
  if watched == buf || !exists('*listener_add') || !has('timers')
    return
  endif
  if listener > 0
    listener_remove(listener)
  endif
  watched = buf
  listener = buf > 0 ? listener_add(Schedule, buf) : 0
enddef

# Only publish the existence of another edit, never its name or count.
# The foreground file already passed the workspace and privacy gates.
def OtherChanges(): bool
  for info in getbufinfo({bufmodified: 1, buflisted: 1, bufloaded: 1})
    var buf = info.bufnr
    if buf != bufnr() && info.changed && info.listed && info.loaded
        && empty(getbufvar(buf, '&buftype')) && empty(getbufvar(buf, '&key', ''))
        && bufname(buf) !~# '^\a[[:alnum:]+.-]*://' && g:VimrcProjectBuffer(buf)
        && !empty(Location.PublicTarget(info.name))
      return true
    endif
  endfor
  return false
enddef

def Invalidate()
  # The same absolute name can now point at a protected file. Resolve
  # both the label and other edits again on the next refresh.
  source = ''
  resolved = ''
  label = ''
  stale = true
enddef

# Background jobs and batch edits may use setbufline() in hidden files.
# Vim has no TextChanged event for them. Recheck at rest or focus change.
def Recheck()
  Invalidate()
  if has('timers')
    Schedule(bufnr())
  endif
enddef

def ShowOtherChanges(): bool
  if !get(g:, 'jvide_terminal_title_others', $JTERM_JVIDE_TUI ==# 'title-v1')
    return false
  endif
  # SafeState also fires on cursor motion. Scan modified buffers only
  # after a switch or an operation that could affect another buffer.
  if stale
    other_changes = OtherChanges()
    stale = false
  endif
  return other_changes
enddef

def Marker(): string
  var edit = &modified ? '+' : ShowOtherChanges() ? '*' : ''
  var offered = $JTERM_JVIDE_TUI ==# 'title-v1'
  if empty(edit) && (&readonly || !&modifiable) && get(g:, 'jvide_terminal_title_readonly', offered || get(g:, 'jvide_terminal_view', false))
    return ' [RO]'
  endif
  # Editing a file does not clear its imported results. Keep the severity
  # and the edit indicator together until the list changes or is cleared.
  var issue = offered && !empty(resolved) && get(g:, 'jvide_terminal_title_diagnostics', true)
    ? TerminalView.Severity(resolved) : ''
  return empty(issue) && empty(edit) ? '' : ' [' .. issue .. edit .. ']'
enddef

# A diagnostic panel can contain commands, private paths and raw output.
# Only a fixed label can leave Vim, even if a list title is user supplied.
def DiagnosticsLabel(): string
  if $JTERM_JVIDE_TUI !=# 'title-v1' || !empty(get(g:, 'simpleremote_workspace', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {})) || !g:VimrcProjectBuffer(bufnr())
    return ''
  endif
  if &buftype ==# 'nofile' && bufnr() == get(g:, 'jvide_build_log_buffer', -1)
      && exists('b:jvide_build_log')
    return '构建日志'
  elseif &buftype ==# 'quickfix'
    var info = win_gettype() ==# 'loclist' ? getloclist(0, {context: 0}) : getqflist({context: 0})
    if TerminalView.Applies(get(info, 'context', {}))
      return '终端诊断'
    endif
  endif
  return ''
enddef

def Refresh()
  if !g:VimrcTerminalTitle()
    Watch(0)
    if !empty(previous) && !&title
      echoraw(restore .. save)
    endif
    previous = ''
    return
  endif
  var path = g:VimrcLocalProjectSource() && !(exists('+key') && !empty(&key)) ? expand('%:p') : ''
  # Verify the link before publishing an edit, without statting the
  # path on every keypress or subsequent change to the same dirty file.
  if path !=# source || &modified != source_modified
    source = path
    source_modified = &modified
    resolved = Location.PublicTarget(path)
    label = empty(resolved) ? '' : FileLabel(path)
    stale = true
  endif
  Watch(!empty(label) && !&modified ? bufnr() : 0)
  var text = 'JVide'
  # The child may set its own OSC title. Only publish a fixed label, never
  # the command, alias or directory. The popup is current while typing.
  if shell && simpleterminal#VisibleLocal()
    if $JTERM_JVIDE_TUI ==# 'title-v1' && get(g:, 'jvide_terminal_title_shell', true)
        && g:VimrcLocalTerminal() && empty(get(g:, 'simpleremote_workspace', {}))
        && empty(get(g:, 'vimrc_remote_workspace', {}))
      text ..= ShowOtherChanges() ? ' [SH*]' : ' [SH]'
    endif
  elseif !empty(label)
    text ..= Marker() .. ' · ' .. label
  elseif &buftype ==# 'nofile' || &buftype ==# 'quickfix'
    var panel = DiagnosticsLabel()
    if !empty(panel)
      text ..= Marker() .. ' · ' .. panel
    endif
  endif
  if text !=# previous
    echoraw("\e]2;" .. text .. "\x07")
    previous = text
  endif
enddef

def ShellChanged()
  shell = exists('*simpleterminal#VisibleLocal') && simpleterminal#VisibleLocal()
  Invalidate()
  if shell
    # Terminal-Job mode need not reach SafeState before the next F8.
    Refresh()
  else
    # Switching with F7 closes one popup just before opening the next.
    # Wait until the switch is over to avoid flashing the filename.
    Schedule(bufnr())
  endif
enddef

def YieldTitle()
  active = false
  Refresh()
enddef

def Resume()
  previous = ''
  Invalidate()
  Refresh()
enddef

def Start()
  # Plugins and ~/.vimrc.local have now had their say, too.
  active = !PersonalTitle()
  if active
    # Only Vim startup pushes t_ST. On subsequent entries (:!, resume)
    # the child may have replaced the visible title. Retrieve the outer
    # save before recreating both levels, so even a second :! sees the
    # original shell title and no child label flashes on exit.
    if &t_ti ==# enter .. save && &t_te ==# restore .. leave
      &t_ti = enter .. restore .. save .. save
    endif
    augroup jvide_terminal_title
      autocmd!
      autocmd SafeState * call Refresh()
      autocmd BufEnter,BufDelete,BufFilePost * call Invalidate()
      autocmd OptionSet modified,buflisted,buftype,binary,key call Invalidate()
      autocmd OptionSet readonly,modifiable call Recheck()
      autocmd CmdlineLeave : call Invalidate()
      autocmd CursorHold,FocusLost,FocusGained,BufWritePost * call Recheck()
      autocmd ShellCmdPost,VimResume * call Resume()
      autocmd User SimpleTerminalLocalShown,SimpleTerminalLocalHidden call ShellChanged()
      autocmd OptionSet title,titlestring call YieldTitle()
    augroup END
    Refresh()
  endif
enddef

autocmd VimEnter * ++once call Start()
