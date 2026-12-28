vim9script

import '../tasks/test_runs.vim' as Tests
import './marks.vim' as Marks

# The interpreter and adapter come from user settings or the installation.
# Do not interpret launch.json, .env or any arguments read from a repository.
def Program(value: any, label: string = 'Python 解释器'): string
  if type(value) != v:t_string || empty(value) || value =~# '[[:cntrl:]]'
      || (stridx(value, '/') >= 0 && value[0] !=# '/')
    throw 'JVide: ' .. label .. '必须为绝对路径或 PATH 中的程序名'
  endif
  var resolved = exepath(value)
  if empty(resolved) || resolved[0] !=# '/'
    throw 'JVide: 找不到 ' .. label .. ' ' .. strtrans(value)
  endif
  # Resolving virtualenv symlinks here would select the base installation.
  return resolved
enddef

def LldbAdapterName(): string
  var custom: any = get(g:, 'jvide_debug_lldb_adapter', '')
  if type(custom) == v:t_string && !empty(custom)
    return custom
  endif
  for candidate in ['lldb-dap', 'lldb-vscode', 'codelldb']
    if executable(candidate)
      return candidate
    endif
  endfor
  return ''
enddef

export def Language(ext: string = ''): string
  var suffix = empty(ext) ? expand('%:e') : ext
  if suffix ==# 'py'
    return 'python'
  elseif suffix ==# 'go'
    var dlv: any = get(g:, 'jvide_debug_go_adapter', 'dlv')
    return type(dlv) == v:t_string && !empty(dlv) && executable(dlv) ? 'go' : ''
  elseif index(['rs', 'c', 'cc', 'cpp', 'cxx'], suffix) >= 0
    var prog: any = get(g:, 'jvide_debug_native_program', '')
    return type(prog) == v:t_string && !empty(prog) && !empty(LldbAdapterName()) ? 'lldb' : ''
  endif
  return ''
enddef

export def Adapter(lang: string = 'python'): list<string>
  if lang ==# 'go'
    return [Program(get(g:, 'jvide_debug_go_adapter', 'dlv'), 'Delve 调试器'), 'dap']
  elseif lang ==# 'lldb'
    var lldb = LldbAdapterName()
    if empty(lldb)
      throw 'JVide: 找不到 lldb-dap / codelldb，请安装或设置 g:jvide_debug_lldb_adapter'
    endif
    return [Program(lldb, 'LLDB 调试器')]
  endif
  var bundled = g:jvide_root .. '/target/debugpy/bin/python'
  var selected: any = get(g:, 'jvide_debug_adapter_python', executable(bundled) ? bundled : 'python3')
  return [Program(selected, 'Python 解释器'), '-I', '-m', 'debugpy.adapter']
enddef

export def Local(): bool
  return has('job') && has('channel') && has('timers') && has('signs')
    && !&diff && g:VimrcLocalProjectSource() && !empty(Language())
enddef

export def InRoot(root: string, path: string): bool
  return !empty(root) && root[0] ==# '/' && path[0] ==# '/' && path !~# '[[:cntrl:]]'
    && stridx(path, root ==# '/' ? '/' : root .. '/') == 0
enddef

export def Context(): dict<any>
  if !Local()
    throw 'JVide: 请在本地项目的受支持源文件（Python/Go/Rust/C/C++）中调试'
  endif
  var root = g:VimrcProjectRoot('', true)
  var file = expand('%:p')
  if !InRoot(root, file) || resolve(file) !=# file || !filereadable(file) || getftype(file) !=# 'file'
    throw 'JVide: 请在项目内打开已保存的常规文件'
  endif
  return {root: root, file: file, lang: Language()}
enddef

def TestStop(test: dict<any>, row: dict<any>): number
  var selection = row
  if empty(selection)
    for item in g:VimrcTestIndex().items
      if item.label ==# test.label
        selection = item
        break
      endif
    endfor
  endif
  var declaration = get(selection, 'lnum', 0)
  if declaration < 1
    throw 'JVide: 未找到测试声明，请从当前文件的测试列表中选择'
  endif
  if get(selection, 'run_id', 0) > 0
    var failure = g:VimrcIndexedFailure(selection.run_id, test.runner, test.label)
    if !empty(failure)
      return failure.lnum
    endif
  endif
  # Stop inside the test, not on the def evaluated during pytest collection.
  var level = indent(declaration)
  for n in range(declaration + 1, min([line('$'), declaration + 128]))
    var text = getline(n)
    if text =~# '^\s*\%($\|#\)' || text =~# '^\s*)\s*\%(\->.*\)\?:\s*$'
      continue
    endif
    if indent(n) <= level
      break
    endif
    return n
  endfor
  return declaration
enddef

export def Build(kind: string, row: dict<any>): dict<any>
  var target = Context()
  if &modified || g:VimrcTaskState().running
    throw 'JVide: 请先保存文件并等待当前任务结束'
  endif
  var root = target.root
  var file = target.file
  var lang = target.lang
  var points = Marks.All(root)
  var config: dict<any> = {}
  var temporary = 0
  if lang ==# 'go'
    if kind ==# 'test'
      throw 'JVide: Go 测试调试请使用 :JVideDebug file 在测试包中运行或先设置断点'
    endif
    config = {name: expand('%:t'), type: 'go', request: 'launch', mode: 'debug',
      program: fnamemodify(file, ':h'), cwd: root, args: get(g:, 'jvide_debug_args', []),
      stopOnEntry: empty(points)}
  elseif lang ==# 'lldb'
    if kind ==# 'test'
      throw 'JVide: 原生程序请将测试可执行文件设为 g:jvide_debug_native_program 后用 :JVideDebug file 调试'
    endif
    var prog = Program(get(g:, 'jvide_debug_native_program', ''), '可执行程序')
    var native_args: any = get(g:, 'jvide_debug_native_args', [])
    config = {name: fnamemodify(prog, ':t'), type: 'lldb', request: 'launch',
      program: prog, cwd: root, args: type(native_args) == v:t_list ? native_args : [],
      stopOnEntry: empty(points)}
  else
    config = {name: expand('%:t'), type: 'python', request: 'launch',
      cwd: root, console: 'internalConsole', redirectOutput: true, subProcess: false,
      justMyCode: true, stopOnEntry: empty(points)}
    if kind ==# 'test'
      var spec = Tests.Plan(root, 'nearest', {}, row)
      if has_key(spec, 'error')
        throw 'JVide: ' .. spec.error
      endif
      if !Tests.Debuggable(spec.argv)
        throw 'JVide: 测试调试需要使用 python -m pytest 的项目运行器'
      endif
      config.python = [Program(spec.argv[0])]
      config.module = 'pytest'
      config.args = spec.argv[3 :]
      config.name = spec.test.label
      config.stopOnEntry = false
      temporary = TestStop(spec.test, row)
      if index(get(points, file, []), temporary) < 0
        points[file] = sort(get(points, file, []) + [temporary], 'n')
      else
        temporary = 0
      endif
    else
      config.python = [Program(get(g:, 'jvide_debug_python', 'python3'))]
      config.program = file
      config.args = []
    endif
  endif
  for path in keys(points)
    if !InRoot(root, path) || resolve(path) !=# path || getftype(path) !=# 'file'
      throw 'JVide: 断点文件已移出当前项目，请先清理断点'
    endif
  endfor
  for info in getbufinfo({bufmodified: 1})
    if info.name ==# file || has_key(points, info.name)
      throw 'JVide: 断点所在的文件有未保存的修改'
    endif
  endfor
  return {root: root, file: file, adapter_id: lang, adapter: Adapter(lang), launch: config,
    points: points, temporary: temporary, temporary_file: temporary > 0 ? file : ''}
enddef
