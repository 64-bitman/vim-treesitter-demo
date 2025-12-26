vim9script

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

# vim: ts=4 sts=4 sw=4 et
