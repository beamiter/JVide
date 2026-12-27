vim9script
# A status list is rooted at the checkout even when its source buffer is
# nested. Verify the actual index, including a same-named file below cwd.
set nocompatible nomore hidden
var root = fnamemodify(expand('<sfile>:p:h'), ':h')
execute 'set runtimepath^=' .. fnameescape(root)
g:simplegit_auto_enable = 0
g:simplegit_watch = 0
g:simplegit_status_auto_refresh = 0
runtime plugin/simplegit.vim

var repo = tempname() .. ' test '
def Git(args: string): string
  var result = system('git -C ' .. shellescape(repo) .. ' ' .. args)
  assert_equal(0, v:shell_error, args .. ' ' .. result)
  return result
enddef

def WaitRow(name: string, state: string): bool
  for _ in range(250)
    if bufname() ==# 'simplegit://status'
      var row = index(get(b:, 'simplegit_paths', []), name) + 1
      if row > 1 && getline(row) ==# state .. ' ' .. name
        cursor(row, 1)
        return true
      endif
    endif
    sleep 20m
  endfor
  assert_report('missing ' .. state .. ' ' .. name .. ' in ' .. string(getline(1, '$')))
  return false
enddef

try
  mkdir(repo .. '/nested/nested', 'p')
  Git('init -q')
  Git('config status.relativePaths true')
  var names = ['[a].txt', 'a.txt', 'nested/[a].txt', 'nested/nested/[a].txt']
  for name in names
    writefile(['initial'], repo .. '/' .. name)
  endfor
  Git('add --all')
  Git('-c user.name=Test -c user.email=test@example.org commit --no-gpg-sign -qm initial')
  for name in names
    writefile(['changed'], repo .. '/' .. name)
  endfor
  execute 'edit ' .. fnameescape(repo .. '/nested/[a].txt')
  simplegit#Enable()
  simplegit#Status()
  for name in ['[a].txt', 'nested/[a].txt']
    if !WaitRow(name, ' M')
      break
    endif
    feedkeys('a', 'xt')
    if !WaitRow(name, 'M ')
      break
    endif
    assert_equal(name .. "\n", Git('diff --cached --name-only'))
    feedkeys('u', 'xt')
    if !WaitRow(name, ' M')
      break
    endif
    assert_equal('', Git('diff --cached --name-only'))
  endfor
finally
  simplegit#Disable()
  delete(repo, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, root .. '/tests/status-path-errors.log')
  cquit 1
endif
qall!
