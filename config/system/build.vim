vim9script

# Build once per checkout on explicit request. A reload during a build
# retains this controller, its pending callbacks and the bounded log.
var phase = 'idle'
var log: list<string> = []
var current: job
var from_update = false
var generation = 0

def g:JVideBuilding(): bool
  return phase ==# 'running' || phase ==# 'stopping'
enddef

def Append(token: number, message: string)
  if token == generation && !empty(message)
    add(log, message)
    if len(log) > 80
      remove(log, 0)
    endif
  endif
enddef

def Finish(token: number, status: number)
  if token != generation
    return
  endif
  if phase ==# 'stopping'
    phase = 'stopped'
  elseif status != 0
    phase = 'failed'
    g:VimrcWarn(printf('构建失败（退出码 %d），运行 :JVideBuildStatus 查看日志', status))
  else
    phase = 'ready'
    g:VimrcInfo('构建完成，运行 :JVideDaemonRestart 热切换新二进制（或重启 Vim）')
    silent doautocmd <nomodeline> User JVideBuildComplete
  endif
enddef

def g:JVideBuild(updated: bool = false)
  if g:JVideBuilding() || g:JVidePulling()
    g:VimrcInfo('JVide 正在更新或构建中')
    return
  endif
  generation += 1
  const token = generation
  log = []
  from_update = updated
  var script = g:vimrc_context.root .. '/utils/build.sh'
  if !filereadable(script) || !executable('bash') || !has('job')
    phase = 'failed'
    g:VimrcWarn('需要 bash、Vim +job 和构建脚本 ' .. script)
    return
  endif
  phase = 'running'
  g:VimrcInfo('正在构建 jvide-daemon，运行 :JVideBuildStatus 查看进度')
  try
    current = job_start(['bash', script], {
      in_io: 'null', out_mode: 'nl', err_io: 'out',
      out_cb: (_, line) => Append(token, line),
      exit_cb: (_, status) => Finish(token, status),
    })
    if job_status(current) ==# 'fail'
      Finish(token, -1)
    endif
  catch
    phase = 'failed'
    Append(token, v:exception)
    g:VimrcWarn('无法启动构建: ' .. v:exception)
  endtry
enddef

def g:JVideStopBuild(updated_only: bool = false)
  if phase ==# 'running' && (!updated_only || from_update)
    phase = 'stopping'
    job_stop(current)
  endif
enddef

def Status()
  g:VimrcInfo('jvide-daemon build ' .. phase)
  for line in log
    echomsg '  ' .. line
  endfor
enddef

def g:JVideConfigureBuild()
  augroup jvide_build
    autocmd!
    autocmd VimLeavePre * call g:JVideStopBuild()
  augroup END
enddef

def g:JVideDaemonRestart()
  if !exists('*jvide#daemon#Restart')
    g:VimrcWarn('jvide-daemon 运行时未加载')
    return
  endif
  try
    var info = jvide#daemon#Restart()
    g:VimrcInfo(printf('jvide-daemon 已热重启 · PID %d · %s（重连 %d 个服务）',
      info.pid, info.path, info.detached_sessions))
  catch
    g:VimrcWarn('热重启失败: ' .. v:exception)
  endtry
enddef

def PrintDaemonStatus(data: dict<any>)
  if !get(data, 'running', false)
    g:VimrcInfo('jvide-daemon 未运行 · ' .. get(data, 'path', '(not found)'))
    return
  endif
  var up_s = get(data, 'uptime_ms', 0) / 1000.0
  echomsg printf('[JVide] jvide-daemon %s · PID %d · 运行 %.1fs · 活跃会话 %d（排空 %d）',
    string(get(data, 'version', '?')), get(data, 'pid', 0), up_s,
    get(data, 'active_sessions', 0), get(data, 'draining_sessions', 0))
  echomsg '  binary: ' .. string(get(data, 'path', ''))
  var svcs = get(data, 'services', [])
  if type(svcs) == v:t_list
    for s in svcs
      if type(s) == v:t_dict
        echomsg printf('  %-18s id=%-4s in=%-6d out=%-6d restarts=%d up=%.1fs',
          string(get(s, 'name', '')), string(get(s, 'id', '')),
          get(s, 'frames_in', 0), get(s, 'frames_out', 0),
          get(s, 'restarts', 0), get(s, 'uptime_ms', 0) / 1000.0)
      endif
    endfor
  endif
enddef

def g:JVideDaemonStatus()
  if !exists('*jvide#daemon#Metrics')
    g:VimrcWarn('jvide-daemon 运行时未加载')
    return
  endif
  jvide#daemon#Metrics(PrintDaemonStatus)
enddef

command! JVideBuild call g:JVideBuild()
command! JVideBuildStatus call Status()
command! JVideBuildStop call g:JVideStopBuild()
command! JVideDaemonRestart call g:JVideDaemonRestart()
command! JVideDaemonStatus call g:JVideDaemonStatus()

# Preserve old mappings to the bootstrap commands.
command! VimrcBootstrapRetry call g:JVideBuild()
command! VimrcBootstrapStatus call Status()
command! VimrcBootstrapStop call g:JVideStopBuild()

g:JVideConfigureBuild()
