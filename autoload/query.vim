vim9script

import autoload "./types.vim" as t

# Represents a compiled predicate
class Predicate
    # Excluding "not-" or "any-" prefixes but including the "?" suffix
    var name: string
    var args: tuple<...list<any>> # Tuple of arguments after the predicate name

    var not: bool
    var any: bool

    def new(args: list<any>)
        this.name = args[0]

        # A predicate may have both "not-" and "any-", so account for both
        if this.name[: 4] == "not-"
            this.not = true
            this.name = this.name[: 4]
        endif
        if this.name[: 4] == "any-"
            this.any = true
            this.name = this.name[: 4]
        endif

        this.args = list2tuple(args[1 :])
    enddef
endclass

# Represents a compiled directive
class Directive
    var name: string # Includes the ">" suffix
    var args: tuple<...list<any>> # Tuple of arguments after the directive name

    def new(args: list<any>)
        this.name = args[0]
        this.args = list2tuple(args[1 :])
    enddef
endclass

# Represents a compiled pattern from a Query object. When it is created, it
# compiles all the predicates/directives within it as well.
class Pattern
    var index: number

    var predicates: list<object<Predicate>> = []
    var directives: list<object<Directive>> = []

    def new(this.index, pattern: list<list<any>>)
        for args: list<any> in pattern
            var suffix: string = args[0][-1]

            if suffix == "?"
                # Is a predicate
                this.predicates += [Predicate.new(args)]
            elseif suffix == "!"
                # Is a directive
                this.directives += [Directive.new(args)]
            endif
        endfor
    enddef
endclass

# Represents a treesitter query. It creates the TSQuery object and then compiles
# all its captures, predicates, and directives into the object.
#
# How compiling is done:
# - Inspect the query and get the patterns and captures
#   - Save the captures in the object. The index of the capture in the tuple is
#     its numeric ID, which is used to search up the name of a capture ID later.
#   - For each pattern, which is a list of predicates/directives:
#     - Create a Pattern object and add it to the array of patterns
#
export class Query
    var _query: t.TSQuery

    var _captures: tuple<...list<string>>
    var _patterns: list<object<Pattern>> = [] # The pattern index is the index

    def new(language: string, query: string)
        this._query = tsquery_new(language, query)

        var inspect: dict<any> = tsquery_inspect(this._query)
        var index: number = 0

        this._captures = inspect.captures
        
        for pattern: list<list<any>> in inspect.patterns
            this._patterns += [Pattern.new(index, pattern)]
            index += 1
        endfor

        g:test = this._patterns
    enddef
endclass

# vim: ts=4 sts=4 sw=4 et
