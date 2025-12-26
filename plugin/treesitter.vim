vim9script

import autoload "../autoload/languagetree.vim" as lt
import autoload "../autoload/types.vim" as t

def OnRedraw()
    var tree: object<lt.LanguageTree> = b:languagetree

    tree.StartParse()
enddef

def AttachBuffer(buf: number)
    ts_load("markdown", "/usr/lib/tree_sitter/markdown.so")

    var tree: object<lt.LanguageTree> = lt.LanguageTree.new("markdown", buf)

    setbufvar(buf, "languagetree", tree)

    tree.StartParse()

    redraw_listener_add({on_start: OnRedraw})
enddef

:command! -nargs=1 TSAttach AttachBuffer(str2nr(<q-args>))

# vim: ts=4 sts=4 sw=4 et
