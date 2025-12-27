vim9script

import autoload "./util.vim" as util
import autoload "./query.vim" as query
import autoload "./types.vim" as t

enum LanguageTreeSourceType
    Buffer,
    String
endenum

# Represents a tree of TSTree objects, each representing a language that is the
# root or is injecfted.
#
# Main control flow looks like this:
#
# - Create the object.
#   - Create the TSParser object.
#   - Check if language has a injection query file for it. If it does, then load
#     the file and create the Query object.
#   - If source is a buffer, then start listening for changes.
#   - Mark the languagetree as invalid at first until we first parse the source.
# 
# - If the source is a buffer and the buffer is modified
#   - Edit the tree
#   - Mark the tree as invalid and all child trees invalid as well
#   - Call callbacks
#
# - If the source is a string, then the languagetree source cannot be modified
#
# - When a user of the languagetree object asks for the tree ahead of time
#   - Parse the source for "parse_alloc_time" milliseconds.
#     - If the parser still requires more time then defer the next parse later
#     - If the tree was returned, then validate the languagetree and child trees.
#       - Call callbacks
# 
# - When the underlying TSTree is requested (eg. highlighting)
#   - If we are already parsing, cancel the defer cycle
#   - Do a blocking parse and return the TSTree result to the caller
#   - Call callbacks
#
# - Everytime we are finished parsing the source:
#   - Execute the injection query on the result.
#     - Loop through the matches and mark any injected languages.
#       - For each injected language node, create a new LanguageTree object for
#         it and add it to "_children",
#         - If we parsing asynchronously, then also also parse the child
#         languagetree asynchronously.
#         - If the caller wants the TSTree as soon as possible, then do a
#         blocking parse
#         - Repeat the above steps for each injected language
#   - Call callbacks if we have finished parsing everything (including injected
#     language trees)
#
export class LanguageTree
    const _parser: t.TSParser
    const _language: string

    const _source: any
    const _source_type: LanguageTreeSourceType

    var _tree: t.TSTree
    # Ranges in source that have been changed since last tree. If there is no
    # last tree, then this is null.
    var _changes: t.TSRange = null_tuple
    var _valid: bool = false # This does not take in account for child trees

    # Number of milliseconds that each parse slice has until it is deferred
    # later.
    public var parse_alloc_time: number = 25
    # ID of timer used for parsing. If zero then no timer is running.
    var _timer_id: number = 0

    var _children: list<object<LanguageTree>> = []

    # If there is no injection query, then this is null
    const _iquery: object<query.Query> = null_object

    # Create a new LanguageTree object with the specified source. The source may
    # either be a buffer or string that will be parsed.
    def new(this._language, source: any)
        var st: number = type(source)

        if st == v:t_number
            this._source_type = LanguageTreeSourceType.Buffer
        elseif st == v:t_string
            this._source_type = LanguageTreeSourceType.String
        else
            throw printf($"Unknown source type {typename(source)}")
        endif

        this._source = source
        this._parser = tsparser_new()

        # Will error if language is not loaded
        tsparser_set_language(this._parser, this._language)

        # TODO: change way of getting injection query?
        # Get the injection query if available
        var injection_path: string = util.BuildPath(
            expand("<script>:h"), "..", "queries", this._language,
            "injections.scm"
        )

        if filereadable(injection_path)
            this._iquery = query.Query.new(
                this._language, util.LoadString(injection_path)
            )
        endif

        # If source is a buffer, listen for changes
        listener_add(this._OnBufUpdate, this._source, true)
    enddef

    # Invalidate the languagetree and child trees
    def Invalidate()
        this._valid = false

        for child: object<LanguageTree> in this._children
            child.Invalidate()
        endfor
    enddef

    # Called when the buffer is changed, edit the TSTree and invalidate the
    # languagetree and its children.
    def _OnBufUpdate(bufnr: number, startp: number, end: number,
            added: number, changes: list<dict<number>>): void
        if this._tree == null_opaque
            return
        endif

        var d: dict<number> = changes[0]

        var start_lnum: number = d.lnum
        var start_col: number = d.col - 1
        var old_end_lnum: number = d.end + d.added - 1
        var old_end_col: number = col([old_end_lnum, '$']) - 1
        var new_end_lnum: number = d.end - 1
        var new_end_col: number = col([new_end_lnum, '$']) - 1

        var start_byte: number = line2byte(start_lnum) + start_col
        var old_end_byte: number = line2byte(old_end_lnum) + old_end_col
        var new_end_byte: number = line2byte(new_end_lnum) + new_end_col

        tstree_edit(this._tree, start_byte, old_end_byte, new_end_byte,
            (start_lnum, start_col), (old_end_lnum, old_end_col),
            (new_end_lnum, new_end_col)
        )
        this.Invalidate()
    enddef

    def _DeferParseCallback(id: number): void
        var res: t.TSTree = tsparser_parse_buf(
            this._parser, this._source, -1, this._tree
        )

        if res == null_opaque
            return
        endif

        # Finished parsing
        timer_stop(this._timer_id)
        this._timer_id = 0

        if this._tree != null_opaque
            this._changes = tstree_get_changed_ranges(this._tree, res)
        endif
        this._tree = res
        this._valid = true

        this._OnParseFinish(false)
    enddef

    # Start parsing the given buffer. If a tree was returned within
    # "parse_alloc_time", then it is returned, else null is returned and the
    # next parse is deferred later. If "block" is TRUE, fully parse the source
    # until completion and always return a TSTree.
    def _StartBufParse(block: bool): t.TSTree
        var res: t.TSTree

        if block
            res = tsparser_parse_buf(
                this._parser, this._source, -1, this._tree
            )
        else
            res = tsparser_parse_buf(
                this._parser, this._source, this.parse_alloc_time, this._tree
            )
        endif

        if res == null_opaque
            # Defer next parse later (1 ms)
            this._timer_id = timer_start(1, this._DeferParseCallback, {repeat: -1})
            return null_opaque
        endif

        if this._tree != null_opaque
            this._changes = tstree_get_changed_ranges(this._tree, res)
        endif
        this._tree = res
        this._valid = true

        this._OnParseFinish(block)
        return res
    enddef

    def _StartStringParse(): t.TSTree
        var res: t.TSTree = tsparser_parse_string(
            this._parser, this._source, this._tree
        )

        this._tree = res
        this._valid = true

        this._OnParseFinish(true)
        return res
    enddef

    # Start parsing the source within the allocated time frame. If a TSTree was
    # returned, return it, else defer the next parse later and return null. Note
    # that for a string source, it will always return a TSTree (never defer).
    def StartParse(): t.TSTree
        # If languagetree is already valid, then return the existing tree
        if this._valid
            return this._tree
        elseif this._source_type == LanguageTreeSourceType.Buffer
            return this._StartBufParse(false)
        elseif this._source_type == LanguageTreeSourceType.String
            return this._StartStringParse()
        endif
        return null_opaque
    enddef

    # Called when finished parsing the ranges assigned to this languagetree.
    # Query for any injected languages and parse/reparse them as well. If
    # "block" is TRUE, then block until all child trees are parsed, else do it
    # asynchronously.
    def _OnParseFinish(block: bool): void
        if this._iquery != null_object
            var cursor: object<query.QueryCursor> = query.QueryCursor.new(
                this._iquery, this._tree.root
            )

            while cursor.NextMatch()
                var match: query.QueryMatch = cursor.GetMatch()

                if match == null_object
                    # Match is not allowed
                    continue
                endif
            endwhile
        endif
    enddef
endclass

# vim: ts=4 sts=4 sw=4 et
