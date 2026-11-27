" Behaviour checks for a built review session. Source after the session:
"   vim -S <check-session.vim> -S checks.vim -c "call RunChecks('<out>')" -c 'qa!'
" Writes one PASS or FAIL line per check to <out>.

function! s:Check(res, ok, what, detail) abort
  call add(a:res, (a:ok ? 'PASS ' : 'FAIL ') . a:what . (a:ok ? '' : ': ' . a:detail))
endfunction

function! s:FirstLine(tab, win) abort
  return get(getbufline(tabpagebuflist(a:tab)[a:win - 1], 1), 0, '')
endfunction

function! RunChecks(out) abort
  let l:res = []
  let l:side = bufnr('[review files]')

  let l:missing = filter(range(1, tabpagenr('$')), 'index(tabpagebuflist(v:val), l:side) < 0')
  call s:Check(l:res, empty(l:missing), 'file list in every tab', string(l:missing))

  tabnext 2
  call s:Check(l:res, winnr('$') == 3, 'three windows in a file tab', winnr('$'))
  let l:diff = map(range(1, winnr('$')), 'getwinvar(v:val, "&diff")')
  call s:Check(l:res, l:diff == [0, 1, 1], 'diff on original and fix only', string(l:diff))
  let l:nu = map(range(1, winnr('$')), 'getwinvar(v:val, "&number")')
  call s:Check(l:res, l:nu == [0, 1, 1], 'line numbers on original and fix', string(l:nu))
  call s:Check(l:res, winwidth(1) == 36, 'file list is 36 columns', winwidth(1))

  tabfirst
  call win_gotoid(win_getid(1))
  call cursor(1, 1)
  call search('^\s*3\s', 'W')
  execute "normal \<CR>"
  call s:Check(l:res, tabpagenr() == 3, 'Enter opens the tab on that line', tabpagenr())
  call s:Check(l:res, winnr() == 3, 'Enter puts the cursor on the fix', winnr())

  execute "normal \\i"
  call s:Check(l:res, tabpagenr() == 1 && getline('.') =~# '^\s*3\s',
        \ 'leader-i returns to the line of the tab left', tabpagenr() . ' ' . getline('.'))

  tabnext 2
  execute "normal \\t"
  let l:shown = filter(range(2, tabpagenr('$')), 'index(tabpagebuflist(v:val), l:side) >= 0')
  call s:Check(l:res, empty(l:shown), 'leader-t hides the list in file tabs', string(l:shown))
  call s:Check(l:res, index(tabpagebuflist(1), l:side) >= 0, 'tab 1 keeps its list', '')
  execute "normal \\t"
  let l:missing = filter(range(1, tabpagenr('$')), 'index(tabpagebuflist(v:val), l:side) < 0')
  call s:Check(l:res, empty(l:missing), 'leader-t shows the list again', string(l:missing))

  let l:seen = {}
  for l:t in range(2, tabpagenr('$'))
    let l:row = gettabvar(l:t, 'review_row')
    let l:seen[l:row.status] = 1
    if l:row.status ==# 'A'
      call s:Check(l:res, s:FirstLine(l:t, 2) =~# '^(new file', 'new file has a placeholder original', s:FirstLine(l:t, 2))
    elseif l:row.status ==# 'D'
      call s:Check(l:res, s:FirstLine(l:t, 3) ==# '(deleted)', 'deleted file has a placeholder fix', s:FirstLine(l:t, 3))
    elseif l:row.status ==# 'R'
      let l:left = bufname(tabpagebuflist(l:t)[1])
      call s:Check(l:res, l:left =~# 'old\.txt$', 'rename shows the old path on the left', l:left)
    endif
  endfor
  call s:Check(l:res, has_key(l:seen, 'A') && has_key(l:seen, 'D') && has_key(l:seen, 'R'),
        \ 'fixture covers A, D and R', string(keys(l:seen)))

  let l:lines = getbufline(l:side, 1, '$')
  call s:Check(l:res, !empty(filter(copy(l:lines), 'v:val =~# "d1/same\\.h"'))
        \ && !empty(filter(copy(l:lines), 'v:val =~# "d2/same\\.h"')),
        \ 'same file names get their directory', string(l:lines))
  call s:Check(l:res, !empty(filter(copy(l:lines), 'v:val =~# "^\\s*- B blob\\.bin"')),
        \ 'binary file is listed without a tab', string(l:lines))

  call writefile(l:res, a:out)
endfunction
