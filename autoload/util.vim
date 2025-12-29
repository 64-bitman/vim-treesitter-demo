vim9script

import autoload "../autoload/types.vim" as t

# Load a string representing the contents of a file
export def LoadString(file: string): string
    return readfile(file)->join("\n")
enddef

# Merge the given path components into a single string using the correct path
# separator
export def BuildPath(...components: list<string>): string
    var sep: string

    if has("unix")
        sep = "/"
    else
        sep = '\'
    endif

    return components->join(sep)
enddef

# Get the text that the node represents from the given buffer
export def GetNodeText(node: t.TSNode, buffer: number): string
    const start: t.TSPoint = node.start_point
    const end: t.TSPoint = node.end_point

    return getregion(
        [buffer, start[0], start[1], 0],
        [buffer, end[0], end[1], 0],
        {exclusive: true}
    )->join("\n")
enddef

# Convert a TSMutRegion to a TSRegion
export def TSMutRegion2Region(region: t.TSMutRegion): t.TSRegion
    return list2tuple(region)
enddef

# vim: ts=4 sts=4 sw=4 et
