vim9script

import autoload "./types.vim" as t

# Represents a query match from a query cursor. When NextMatch() or
# NextCapture() is called on the cursor, then the previous query match becomes
# invalid. Note that this does not check predicates or applies directives
export class QueryMatch
    var _match: t.TSQueryMatch

    var id: number
    var pattern_index: number
    var captures: dict<list<t.TSNode>>

    # Metadata from directives
    var metadata: dict<any> = {}

    def new(this._match)
        this.id = this._match.id
        this.pattern_index = this._match.pattern_index
        this.captures = this._match.captures
    enddef
endclass

# Represents a compiled predicate
class Predicate
    # Excluding "not-" or "any-" prefixes but including the "?" suffix
    var name: string
    var args: tuple<...list<any>> # Tuple of arguments after the predicate name

    var not: bool
    var any: bool

    # Handler function for this predicate
    var _handler: func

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

        # Set handler function
        if this.name == "eq?"
            this._handler = this._PredicateEq
        elseif this.name == "match?"
            this._handler = this._PredicateMatch
        endif
    enddef

    # Run the predicate against the given match using the captures and return if
    # it is allowed or not.
    def Run(match: object<QueryMatch>): bool
        return this._handler(match)
    enddef

    # eq? predicate handler. Compares a capture against a capture/string.
    # Usage: eq? @capture [@capture|string]
    def _PredicateEq(match: object<QueryMatch>): bool
        return true
    enddef

    # match? predicate handler. Matches a capture against a regular expression
    # Usage: match? @capture [pattern]
    def _PredicateMatch(match: object<QueryMatch>): bool
        return true
    enddef
endclass

# Represents a compiled directive
class Directive
    var name: string # Includes the "!" suffix
    var args: tuple<...list<any>> # Tuple of arguments after the directive name

    # Handler function for this directive
    var _handler: func

    def new(args: list<any>)
        this.name = args[0]
        this.args = list2tuple(args[1 :])

        # Set the handler function
        if this.name == "set!"
            this._handler = this._DirectiveSet
        elseif this.name == "offset!"
            this._handler = this._DirectiveOffset
        endif
    enddef

    # Apply the directive against the given match
    def Run(match: object<QueryMatch>): void
        this._handler(match)
    enddef

    # set! directive handler. Takes a key value pair and adds it to the metadta
    # table of the match.
    # Usage: set! [key] [value]
    def _DirectiveSet(match: object<QueryMatch>): void
        match.metadata[this.args[0]] = this.args[1]
    enddef

    # offset! directive handler. Offsets/changes the range of nodes associated
    # with a capture..
    # Usage: offset! @capture
    def _DirectiveOffset(match: object<QueryMatch>): void
        if has_key(match.captures, args[0]) && len(match.captures[args[0]]) == 0)
            return
        endif
        # TODO: implement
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
    var query: t.TSQuery

    var _captures: tuple<...list<string>>
    # The pattern index is the index in the list
    var _patterns: dict<object<Pattern>>

    def new(language: string, query: string)
        this.query = tsquery_new(language, query)

        var inspect: dict<any> = tsquery_inspect(this.query)

        this._captures = inspect.captures
        
        for [index: string, pattern: list<any>] in items(inspect.patterns)
            this._patterns[index] = Pattern.new(str2nr(index), pattern)
        endfor
    enddef

    # Check the predicates associated with the given pattern from the query
    # match. Returns true if the match is allowed, else false.
    def CheckPredicates(match: object<QueryMatch>): bool
        if !has_key(this._patterns, match.pattern_index)
            # No predicates or directives associated with match, always allow
            return true
        endif

        var pattern: object<Pattern> = this._patterns[match.pattern_index]
        var allow: bool = true

        for predicate: object<Predicate> in pattern.predicates
            if !predicate.Run(match)
                allow = false
                break
            endif
        endfor
        return allow
    enddef

    # Apply the directives associated with the given pattern from the query
    # match.
    def ApplyDirectives(match: object<QueryMatch>): void
        if !has_key(this._patterns, match.pattern_index)
            return
        endif

        var pattern: object<Pattern> = this._patterns[match.pattern_index]

        for directive: object<Directive> in pattern.directives
            directive.Run(match)
        endfor
    enddef
endclass

# Represents a cursor for a treesitter query. It automatically applies
# directives and checks predicates for each match/capture. If a match does not
# pass the predicates, then it is removed from the cursor.
export class QueryCursor
    var _cursor: t.TSQueryCursor
    var query: object<Query>
    var _node: t.TSNode

    # May be null if match is not allowed
    var _match: object<QueryMatch>

    def new(this.query, this._node, opts: dict<any> = {})
        this._cursor = tsquerycursor_new(opts)

        # Execute cursor on query
        tsquerycursor_exec(this._cursor, this.query.query, this._node)
    enddef

    # Get the next match from the cursor and returns true if there is a next
    # match, else false. To get the result, call GetMatch().
    def NextMatch(): bool
        var match: t.TSQueryMatch = tsquerycursor_next_match(this._cursor)

        if match == null_opaque
            return false
        endif

        this._match = QueryMatch.new(match)

        if !this.query.CheckPredicates(this._match)
            tsquerycursor_remove_match(this._cursor, this._match.id)
            this._match = null_object
        endif
        this.query.ApplyDirectives(this._match)
        return true
    enddef

    # Returns the current match. If the match did not pass its predicates, then
    # null is returned.
    def GetMatch(): object<QueryMatch>
        return this._match
    enddef
endclass

# vim: ts=4 sts=4 sw=4 et
