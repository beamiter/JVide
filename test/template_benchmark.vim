vim9script

# Run from the checkout with vim -Nu NONE -i NONE -n -es -S test/template_benchmark.vim
# Set MULTI_RUNTIME to another runtime directory to compare the same workload.
# One warm-up, then seven rounds. Selection setup is outside both timers.
set nocompatible encoding=utf-8 nomore noswapfile nowrap columns=130 lines=35
const RUNTIME = empty($MULTI_RUNTIME) ? getcwd() .. '/runtime' : $MULTI_RUNTIME
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simplemulti_preview_lines = 1
runtime plugin/simplemulti.vim

const PREFIX = repeat('中', 1000000)
const TEMPLATE = 'id_{n:2}_{text}'
const KEYS = ":SimpleMultiTemplate\<CR>" .. TEMPLATE .. "\<CR>"
const ROUNDS = 7
var totals: list<float> = []
var prompts: list<float> = []
var entered: list<number> = []
var prompt_ms = 0.0
var changes = 0
var preview: list<string> = []

def Capture()
  if getcmdtype() !=# '@'
    return
  endif
  prompt_ms = reltimefloat(reltime(entered)) * 1000.0
  for id in popup_list()
    if getwinvar(id, 'simplemulti_preview', false)
      preview = getbufline(winbufnr(id), 1, '$')
    endif
  endfor
enddef

autocmd CmdlineEnter * if getcmdtype() ==# '@' | entered = reltime() | endif
autocmd CmdlineChanged * if getcmdtype() ==# '@' | changes += 1 | endif
autocmd CmdlineLeave * Capture()

try
  for i in range(ROUNDS + 1)
    enew!
    setlocal bufhidden=wipe
    setline(1, PREFIX .. 'cart')
    &l:undolevels = &l:undolevels
    assert_true(simplemulti#SelectRanges([{lnum: 1, col: strlen(PREFIX) + 1, length: 4}]))
    entered = []
    prompt_ms = 0.0
    changes = 0
    preview = []

    # Include prompt setup, all 15 keystrokes, confirmation and the edit.
    var start = reltime()
    feedkeys(KEYS, 'xt')
    var total_ms = reltimefloat(reltime(start)) * 1000.0

    assert_equal(strlen(TEMPLATE), changes)
    assert_true(prompt_ms > 0 && prompt_ms <= total_ms)
    assert_equal(2, len(preview))
    assert_match('^1 - …中\+cart$', get(preview, 0, ''))
    assert_match('^1 + …中\+id_01_cart$', get(preview, 1, ''))
    assert_equal([], popup_list())
    assert_equal(1, line('$'))
    assert_true(getline(1) ==# PREFIX .. 'id_01_cart', 'unexpected replacement or damaged prefix')
    if i > 0
      add(totals, total_ms)
      add(prompts, prompt_ms)
    endif
  endfor
catch
  assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
writefile([json_encode({vim: v:version, runtime: RUNTIME, rounds: ROUNDS, prefix_bytes: strlen(PREFIX),
  template: TEMPLATE, total_median_ms: sort(totals, 'f')[ROUNDS / 2],
  prompt_median_ms: sort(prompts, 'f')[ROUNDS / 2]})], '/dev/stdout', 'a')
qall!
