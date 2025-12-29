vim9script

import autoload "../autoload/languagetree.vim" as lt
import autoload "../autoload/types.vim" as t

def OnParse(tree: object<lt.LanguageTree>): void
    echom "finished!"
enddef

def AttachBuffer(buf: number): void
    ts_load("markdown", "/usr/lib/tree_sitter/markdown.so")
    ts_load("c", "/usr/lib/tree_sitter/c.so")
    ts_load("html", "/usr/local/lib/tree_sitter/html.so")

    var tree: object<lt.LanguageTree> = lt.LanguageTree.new("markdown", buf)

    setbufvar(buf, "languagetree", tree)

    tree.Parse(OnParse)
enddef

def InspectTree(tree: object<lt.LanguageTree>, indent: number): list<string>
    var out: list<string> = []
    var roots: list<t.TSNode> = tree.GetRoots()
    var children: list<object<lt.LanguageTree>> = tree.GetChildren()

    echom roots[0].string
    return out
enddef


def Inspect(buf: number): void
    var tree: object<lt.LanguageTree> = getbufvar(buf, "languagetree", null_object)

    InspectTree(tree, 0)
enddef

:command! -nargs=1 TSAttach AttachBuffer(str2nr(<q-args>))

:command! TSInspect Inspect(bufnr("%"))

# vim: ts=4 sts=4 sw=4 et
