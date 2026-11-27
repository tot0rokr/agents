" review-vim-diff: build one review session from a manifest and a tab table.
"
" Set by the generated session file before this script is sourced:
"   g:review_manifest  manifest.json (units: label, dir, base, target)
"   g:review_tabs      tabs.tsv: tab, label, status, binary, path, old path, prev tab
"
" Tab 1 holds the file list and the index file. Every other tab is one file:
"   file list | original at the unit's base (read-only) | the fix
" The fix is the worktree file, or a read-only copy at the unit's target ref.
"
" Only window- and buffer-local settings are touched, so the user's own
" config stays in charge. Keys (buffer-local): <CR> on a list line opens that
" tab, <Leader>i goes back to tab 1, <Leader>t hides or shows the list.

let s:width = get(g:, 'review_sidebar_width', 36)
let s:show = 1
let s:side = -1
let s:line_of = {}

function! s:ReadJson(path) abort
  return json_decode(join(readfile(a:path), "\n"))
endfunction

let s:manifest = s:ReadJson(g:review_manifest)
let s:units = {}
for s:u in s:manifest.units
  let s:units[s:u.label] = s:u
endfor
let s:rows = []
for s:line in readfile(g:review_tabs)
  if empty(s:line) || s:line =~# '^#'
    continue
  endif
  let s:f = split(s:line, "\t", 1)
  call add(s:rows, {'tab': s:f[0], 'label': s:f[1], 'status': s:f[2],
        \ 'binary': s:f[3] ==# '1', 'path': s:f[4], 'old': s:f[5], 'prev': s:f[6]})
endfor

function! s:GitShow(unit, ref, path) abort
  let l:lines = systemlist('git -C ' . shellescape(a:unit.dir) . ' show '
        \ . shellescape(a:ref . ':' . a:path))
  return {'ok': !v:shell_error, 'lines': l:lines}
endfunction

function! s:DetectFiletype(path) abort
  if has('nvim') && luaeval('vim.filetype ~= nil and vim.filetype.match ~= nil')
    let l:ft = luaeval('vim.filetype.match({ filename = _A })', a:path)
    if type(l:ft) == v:t_string && !empty(l:ft)
      let &l:filetype = l:ft
    endif
  else
    silent! execute 'doautocmd filetypedetect BufRead ' . fnameescape(a:path)
  endif
endfunction

" Fill the current, empty buffer as a read-only scratch copy.
function! s:Scratch(name, lines, path) abort
  call setline(1, a:lines)
  setlocal buftype=nofile bufhidden=hide noswapfile nomodifiable readonly
  execute 'silent file ' . fnameescape(a:name)
  call s:DetectFiletype(a:path)
endfunction

function! s:SetupPane() abort
  setlocal number
  nnoremap <buffer> <silent> <Leader>i :ReviewIndex<CR>
  nnoremap <buffer> <silent> <Leader>t :ReviewSidebarToggle<CR>
endfunction

" --- file list ----------------------------------------------------------

function! s:SidebarWin() abort
  for l:w in range(1, winnr('$'))
    if winbufnr(l:w) == s:side
      return win_getid(l:w)
    endif
  endfor
  return 0
endfunction

function! s:SetupSidebarWin() abort
  execute 'vertical resize ' . s:width
  setlocal nodiff noscrollbind nocursorbind nofoldenable foldcolumn=0
  setlocal winfixwidth nonumber norelativenumber nowrap nolist nospell cursorline
  if exists('+signcolumn')
    setlocal signcolumn=no
  endif
  if exists('+winfixbuf')
    setlocal winfixbuf
  endif
endfunction

function! s:AddSidebar() abort
  execute 'topleft vertical ' . s:width . 'split'
  execute 'buffer ' . s:side
  call s:SetupSidebarWin()
endfunction

function! s:Shorten(name, room) abort
  if strchars(a:name) <= a:room
    return a:name
  endif
  let l:head = (a:room - 1) / 2
  let l:tail = a:room - 1 - l:head
  return strcharpart(a:name, 0, l:head) . '~' . strcharpart(a:name, strchars(a:name) - l:tail)
endfunction

function! s:FillSidebar() abort
  let l:seen = {}
  for l:r in s:rows
    let l:key = l:r.label . "\t" . fnamemodify(l:r.path, ':t')
    let l:seen[l:key] = get(l:seen, l:key, 0) + 1
  endfor
  let l:room = s:width - 7
  let l:ld = get(g:, 'mapleader', '\')
  let l:ld = l:ld ==# ' ' ? '<Space>' : l:ld
  let l:title = get(s:manifest, 'title', '')
  let l:title = type(l:title) == v:t_string && !empty(l:title) ? l:title : s:manifest.name
  let l:lines = [' ' . l:title,
        \ ' <CR> open  ' . l:ld . 'i index  ' . l:ld . 't list', '', '    1   (index)', '']
  let s:line_of = {1: 4}
  let l:cur = ''
  for l:r in s:rows
    if l:r.label !=# l:cur
      let l:cur = l:r.label
      let l:n = len(filter(copy(s:rows), 'v:val.label ==# l:cur'))
      if l:cur !=# s:rows[0].label
        call add(l:lines, '')
      endif
      call add(l:lines, ' ' . l:cur . '  (' . l:n . ')')
    endif
    let l:name = fnamemodify(l:r.path, ':t')
    if l:seen[l:r.label . "\t" . l:name] > 1
      let l:name = fnamemodify(l:r.path, ':h:t') . '/' . l:name
    endif
    let l:flag = l:r.binary ? 'B' : (l:r.status ==# 'M' ? ' ' : l:r.status)
    let l:num = l:r.tab ==# '-' ? '    -' : printf('%5d', str2nr(l:r.tab))
    call add(l:lines, l:num . ' ' . l:flag . ' ' . s:Shorten(l:name, l:room))
    if l:r.tab !=# '-'
      let s:line_of[str2nr(l:r.tab)] = len(l:lines)
    endif
  endfor
  call setbufvar(s:side, '&modifiable', 1)
  call setbufline(s:side, 1, l:lines)
  call setbufvar(s:side, '&modifiable', 0)
endfunction

function! s:SyncSidebar() abort
  let l:w = s:SidebarWin()
  if l:w && has_key(s:line_of, tabpagenr())
    call win_execute(l:w, 'call cursor(' . s:line_of[tabpagenr()] . ', 1)')
  endif
endfunction

function! s:EnsureSidebar() abort
  if tabpagenr() == 1 || !exists('t:review_row')
    return
  endif
  let l:w = s:SidebarWin()
  if s:show && !l:w
    let l:keep = win_getid()
    call s:AddSidebar()
    call win_gotoid(l:keep)
    wincmd =
  elseif !s:show && l:w && winnr('$') > 1
    execute win_id2win(l:w) . 'close'
    wincmd =
  endif
endfunction

function! s:Toggle() abort
  let s:show = !s:show
  let l:cur = tabpagenr()
  for l:t in range(2, tabpagenr('$'))
    execute 'noautocmd tabnext ' . l:t
    call s:EnsureSidebar()
  endfor
  execute 'tabnext ' . l:cur
  if l:cur > 1 && exists('t:review_main')
    call win_gotoid(t:review_main)
  endif
endfunction

function! s:Jump() abort
  let l:n = matchstr(getline('.'), '^\s*\zs\d\+')
  if empty(l:n)
    return
  endif
  execute 'tabnext ' . l:n
  if exists('t:review_main')
    call win_gotoid(t:review_main)
  endif
endfunction

" Back to tab 1 with the cursor on the line of the tab just left.
function! s:GoIndex() abort
  let l:from = tabpagenr()
  tabfirst
  let l:w = s:SidebarWin()
  if l:w
    call win_gotoid(l:w)
    call cursor(get(s:line_of, l:from, 4), 1)
  endif
endfunction

command! ReviewIndex call s:GoIndex()
command! ReviewSidebarToggle call s:Toggle()

" --- tab line -----------------------------------------------------------

function! ReviewTabline() abort
  let l:s = ''
  for l:i in range(1, tabpagenr('$'))
    let l:s .= (l:i == tabpagenr() ? '%#TabLineSel#' : '%#TabLine#')
    let l:s .= '%' . l:i . 'T ' . l:i . ':' . gettabvar(l:i, 'review_label', '?') . ' '
  endfor
  return l:s . '%#TabLineFill#%T'
endfunction

if empty(&tabline)
  set tabline=%!ReviewTabline()
endif

" --- one tab per file ---------------------------------------------------

function! s:OpenRow(row) abort
  let l:u = s:units[a:row.label]
  let l:base = empty(get(l:u, 'base', '')) ? 'HEAD' : l:u.base
  let l:target = empty(get(l:u, 'target', '')) ? '' : l:u.target
  let l:lpath = empty(a:row.old) ? a:row.path : a:row.old

  " The new tab's empty buffer becomes the original.
  if a:row.status ==# 'A'
    let l:left = ['(new file: not in ' . l:base . ')']
  else
    let l:got = s:GitShow(l:u, l:base, l:lpath)
    let l:left = l:got.ok ? l:got.lines : ['(not readable at ' . l:base . ')']
  endif
  call s:Scratch('[' . a:row.label . ' ' . l:base . '] ' . l:lpath, l:left, l:lpath)
  let l:leftwin = win_getid()
  call s:AddSidebar()
  call win_gotoid(l:leftwin)
  diffthis
  call s:SetupPane()

  if a:row.status ==# 'D'
    rightbelow vnew
    call s:Scratch('[' . a:row.label . ' deleted] ' . a:row.path, ['(deleted)'], a:row.path)
  elseif empty(l:target)
    silent execute 'rightbelow vsplit ' . fnameescape(l:u.dir . '/' . a:row.path)
  else
    rightbelow vnew
    let l:got = s:GitShow(l:u, l:target, a:row.path)
    call s:Scratch('[' . a:row.label . ' ' . l:target . '] ' . a:row.path,
          \ l:got.ok ? l:got.lines : ['(not readable at ' . l:target . ')'], a:row.path)
  endif
  diffthis
  call s:SetupPane()

  let t:review_row = a:row
  let t:review_label = a:row.label[:6] . ' ' . fnamemodify(a:row.path, ':t')
  let t:review_main = win_getid()
  wincmd =
  normal! gg
  silent! normal! ]c
  normal! zz
endfunction

" --- build --------------------------------------------------------------

" Tab 1: the starting buffer becomes the file list, the index goes right.
silent file [review\ files]
setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
let s:side = bufnr('%')
let t:review_label = 'index'
call s:FillSidebar()
nnoremap <buffer> <silent> <CR> :call <SID>Jump()<CR>
nnoremap <buffer> <silent> <2-LeftMouse> :call <SID>Jump()<CR>
nnoremap <buffer> <silent> <Leader>t :ReviewSidebarToggle<CR>
let s:index = get(s:manifest, 'index', '')
if type(s:index) == v:t_string && !empty(s:index) && filereadable(s:index)
  silent execute 'rightbelow vsplit ' . fnameescape(s:index)
  setlocal readonly nomodifiable number
else
  rightbelow vnew
  call s:Scratch('[review index]', ['(no index file)'], 'index.txt')
endif
let t:review_main = win_getid()
wincmd h
call s:SetupSidebarWin()

for s:r in s:rows
  if s:r.tab ==# '-'
    continue
  endif
  tabnew
  call s:OpenRow(s:r)
  if tabpagenr() != str2nr(s:r.tab)
    echoerr 'review-vim-diff: tab ' . tabpagenr() . ' should be ' . s:r.tab
  endif
endfor

augroup review_vim_diff
  autocmd!
  autocmd TabEnter * call s:EnsureSidebar() | call s:SyncSidebar()
augroup END

tabfirst
call win_gotoid(s:SidebarWin())
call cursor(get(s:line_of, 2, 4), 1)

" Used by review.sh's headless check.
function! ReviewSelfCheck(out) abort
  let l:missing = []
  for l:t in range(1, tabpagenr('$'))
    if index(tabpagebuflist(l:t), s:side) < 0
      call add(l:missing, l:t)
    endif
  endfor
  let l:expected = 1 + len(filter(copy(s:rows), 'v:val.tab !=# "-"'))
  let l:errors = filter(split(execute('messages'), "\n"), 'v:val =~# "^E\\d\\+"')
  call writefile(['tabs=' . tabpagenr('$'), 'expected=' . l:expected,
        \ 'sidebar_missing=' . join(l:missing, ','), 'errors=' . join(l:errors, ' | ')], a:out)
endfunction
