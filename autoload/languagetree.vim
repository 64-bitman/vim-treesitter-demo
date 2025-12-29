vim9script

import autoload "./util.vim" as util
import autoload "./query.vim" as query
import autoload "./types.vim" as t

# Called with LanguageTree object as argument
type ParseCallback = func(object<any>): void
type ParseResult = tuple<t.TSTree, number>

# Simple structure to hold information about an injected language during
# processing.
class InjectedLanguage
    public final regions: list<t.TSRegion> = []
    public final combined_regions: dict<t.TSMutRegion> = {} # Key is pattern index
endclass

export class LanguageTree
    # Parent LanguageTree of this tree if it is a child. Is null if it is the
    # root LanguageTree.
    const _parent: object<LanguageTree>

    # Dictionary of child LanguageTrees from this LanguageTree.
    final _children: dict<object<LanguageTree>> = {}

    # Buffer that this LanguageTree uses, must be set. Note that only the root
    # LanguageTree will listen to changes from the buffer, and will propogate
    # them down to child LanguageTrees.
    const _source: number

    # Language this LanguageTree uses, language must be loaded. Always set
    const _language: string

    # TSParser for this LanguageTree
    const _parser: t.TSParser

    # List of trees managed by this LanguageTree. A LanguageTree can have
    # multiple trees if it is a child of another LanguageTree. Essentially, one
    # LanguageTree manages all regions of a language in the parent LanguageTree
    # (combined or not)
    final _trees: list<t.TSTree> = []

    # List of regions that the parser of this LanguageTree manages. The
    # index of a group represents its ID, which is synced with "_trees". Each
    # region is parsed independently of each other.
    final _regions: list<t.TSRegion> = []

    # Number of valid regions from "_regions".
    var _valid_regions: number = 0

    # Queue of LanguageTrees waiting to have their slice of time to be parsed.
    # This is only used for asynchronous parsing.
    #
    # This is so that if there are many LanguageTrees try to parse, it won't lag
    # Vim. Instead each LanguageTree is done at a time from the queue.
    static final _parse_queue: list<object<LanguageTree>> = []

    # ID of timer used to parse LanguageTrees. If zero, then there are no
    # LanguageTrees in the queue and therefore no timer.
    static var _parse_timer: number = 0

    # Current callback that will be called when finished parsing all regions of
    # this LanguageTree.
    var _parse_callback: ParseCallback

    # Injection query used to find injected languages. May be null if language
    # does not have one.
    const _iquery: query.Query

    # Callbacks that are fired at certain points.
    #
    # Implemented callbacks:
    #
    # "changed":
    # When the LanguageTree has changes
    #
    # "child_added":
    # When a new child languagetree is added
    #
    # "child_removed":
    # When a child languagetree is removed
    final _callbacks: dict<list<func: void>> = {
        "changed": [],
        "child_added": [],
        "child_removed": []
    }

    # Create a new LanguageTree that has no parent
    def new(this._language, this._source)
        this._parser = tsparser_new()
        tsparser_set_language(this._parser, this._language)

        # Since this is the root LanguageTree, then the only region is the
        # entire source
        this._regions->add(this._parser.included_ranges)

        listener_add(this._SourceModifiedCallback, this._source, true)

        const path: string = $"/srv/git/vim-treesitter-demo/queries/
                    \{this._language}/injections.scm"
        if filereadable(path)
            this._iquery = query.Query.new(
                this._language, readfile(path)->join("\n")
            )
        endif
    enddef

    # Create a new LanguageTree that is a child of another LanguageTree (has a
    # parent).
    def newChild(this._language, this._parent)
        this._parser = tsparser_new()
        tsparser_set_language(this._parser, this._language)

        const path: string = $"/srv/git/vim-treesitter-demo/queries/
                    \{this._language}/injections.scm"
        if filereadable(path)
            this._iquery = query.Query.new(
                this._language, readfile(path)->join("\n")
            )
        endif
    enddef

    # Edit the LanguageTree using the given info about the change, and all child
    # LanguageTrees as well.
    def _Edit(start_lnum: number, start_col: number, start_byte: number,
        old_end_lnum: number, old_end_col: number, old_end_byte: number,
        new_end_lnum: number, new_end_col: number, new_end_byte: number): void
        # Reset the ranges, as they may have been changed
        if len(this._regions) > 0
            remove(this._regions, 0, -1)
        endif

        # Edit the TSTree objects and update the included ranges of each TSTree
        for [id: number, tree: t.TSTree] in items(this._trees)
            tstree_edit(tree, start_byte, old_end_byte, new_end_byte,
                (start_lnum, start_col), (old_end_lnum, old_end_col),
                (new_end_lnum, new_end_col)
            )
            this._regions->add(tree.included_ranges)
        endfor
        this._valid_regions = 0

        # Reset the parser
        tsparser_reset(this._parser)

        # Edit children
        for child: object<LanguageTree> in values(this._children)
            child._Edit(
                start_lnum, start_col, start_byte,
                old_end_lnum, old_end_col, old_end_byte,
                new_end_lnum, new_end_col, new_end_byte
            )
        endfor
    enddef

    # Callback for listener_add()
    def _SourceModifiedCallback(_, _, _, _, changes: list<dict<number>>): void
        const d: dict<number> = changes[0]

        const start_lnum: number = d.lnum
        const start_col: number = d.col
        const old_end_lnum: number = d.end + d.added - 1
        const old_end_col: number = col([old_end_lnum, '$']) - 1
        const new_end_lnum: number = d.end - 1
        const new_end_col: number = col([new_end_lnum, '$']) - 1

        const start_byte: number = line2byte(start_lnum) + start_col
        const old_end_byte: number = line2byte(old_end_lnum) + old_end_col
        const new_end_byte: number = line2byte(new_end_lnum) + new_end_col

        this._Edit(
            start_lnum, start_col, start_byte,
            old_end_lnum, old_end_col, old_end_byte,
            new_end_lnum, new_end_col, new_end_byte
        )
    enddef

    # Parse a single region of the LanguageTree within the given timeout. The
    # remaining time in milliseconds is returned. If there are no more regions
    # to be parsed, then -1 is returned.
    def _ParseRegion(timeout: number): number
        if this._valid_regions >= len(this._regions)
            return -1
        endif

        var oldtree: t.TSTree

        # Check if there is an existing TSTree we can build off of.
        if len(this._trees) > this._valid_regions
            oldtree = this._trees[this._valid_regions]
        endif

        const res: ParseResult = tsparser_parse(
            this._parser, this._source, timeout, oldtree
        )

        if res == null_tuple
            return timeout
        endif

        # Replace previous TSTree if there is one, else append it
        if oldtree != null_opaque
            this._trees[this._valid_regions] = res[0]
        else
            this._trees->add(res[0])
        endif
        this._valid_regions += 1
        return res[1]
    enddef

    # Parse all regions of the LanguageTree within the given timeout (-1 for no
    # timeout). Returns remaining time in milliseconds for next parse if all
    # regions have been parsed, else -1.
    def _ParseRegions(timeout: number): number
        if timeout == -1
            while true
                if this._ParseRegion(-1) == -1
                    return 0
                endif
            endwhile
        else
            var remaining: number = timeout

            while remaining > 0
                const leftover: number = this._ParseRegion(remaining)

                if leftover == -1
                    return remaining
                endif

                remaining -= leftover
            endwhile
        endif
        return -1
    enddef

    # Try parsing the current LangaugeTree in the queue with the given timeout.
    # If all LanguageTrees have been parsed in the queue, then true is returned.
    static def _ParseQueueTry(timeout: number): bool
        if len(LanguageTree._parse_queue) == 0
            return true
        endif

        const target: object<LanguageTree> = LanguageTree._parse_queue[0]
        const remaining: number = target._ParseRegions(timeout)

        if remaining > 0
            # Finished parsing all regions, remove LanguageTree from
            # queue and try parsing the next LanguageTree with the
            # remaining time.
            LanguageTree._parse_queue->remove(0)
            target._parse_callback(target)
            target._HandleInjections()

            return LanguageTree._ParseQueueTry(remaining)
        endif
        return false
    enddef

    # Add the LanguageTree to the parse queue. If the parse queue is empty, then
    # the LanguageTree will immediately be parsed, and if it manages to complete
    # parsing all regions, then true is returned. Otherwise it is added to the
    # end of the queue.
    static def _ParseQueueAdd(lt: object<LanguageTree>): bool
        if len(LanguageTree._parse_queue) == 0
            const res: number = lt._ParseRegions(25)

            if res != -1
                lt._HandleInjections()
                return true
            endif
        endif

        LanguageTree._parse_queue->add(lt)

        # Start timer if it isn't running
        if LanguageTree._parse_timer == 0
            LanguageTree._parse_timer = timer_start(1, (id) => {
                if LanguageTree._ParseQueueTry(25)
                    # Finished parsing entire queue, stop timer
                    timer_stop(id)
                    LanguageTree._parse_timer = 0
                endif
            }, {repeat: -1})
        endif

        return false
    enddef

    # Parse the source for this LanguageTree. If "callback" is null, then it is
    # done synchronously, else if "callback" will be called when finished
    # parsing this LanguageTree and all child LanguageTrees.
    #
    # If parsing is able to finish under a given amount of time, then true is
    # returned (and "callback" will not be called). If synchronously parsing,
    # then true is always returned.
    def Parse(Callback: ParseCallback = null_function): bool
        # If already valid, then ignore
        if this._valid_regions == len(this._regions)
            return true
        endif
        if Callback == null_function
            this._ParseRegions(-1)
            this._HandleInjections()
            this._ParseChildren()
            return true
        endif
        this._parse_callback = Callback
        return LanguageTree._ParseQueueAdd(this)
    enddef

    # Parse all child LanguageTrees, similar to "Parse()"
    def _ParseChildren(Callback: ParseCallback = null_function): bool
        var done: bool = true
        for child: object<LanguageTree> in values(this._children)
            if !child.Parse(Callback)
                done = false
            endif
        endfor
        return done
    enddef

    # Detect new injections and add them as children, and remove child
    # LanguageTrees that are not in the source anymore.
    def _HandleInjections(): void
        for [id: number, region: t.TSRegion] in items(this._regions)
            const tree: t.TSTree = this._trees[id]

            this._HandleRegionInjections(region, tree)
        endfor
    enddef

    # Same as "_HandleInjections" but operates on a single region.
    def _HandleRegionInjections(region: t.TSRegion, tree: t.TSTree): void
        const cursor: query.QueryCursor = query.QueryCursor.new(
            this._iquery, tree.root
        )
        final injections: dict<object<InjectedLanguage>> = {}

        while cursor.NextMatch()
            const match: object<query.QueryMatch> = cursor.GetMatch()

            if match == null_object
                continue
            endif

            const info: dict<any> = this._GetInjectionInfo(match)
            var injection: object<InjectedLanguage>

            if has_key(injections, info.language)
                injection = injections[info.language]
            else
                # Check if language is loaded
                if !ts_language_is_loaded(info.language)
                    continue
                endif

                injection = InjectedLanguage.new()
                injections[info.language] = injection
            endif

            if info.combined
                if !has_key(injection.combined_regions, match.pattern_index)
                    injection.combined_regions[match.pattern_index] = []
                endif
                injection.combined_regions[match.pattern_index] += info.region
            else
                injection.regions->add(util.TSMutRegion2Region(info.region))
            endif
        endwhile

        # List of injected languages that have been found. LanguageTrees in
        # "_children" that are not in this list are removed.
        final seen: list<string> = []
        final regions: list<t.TSRegion> = []

        # Create a LanguageTree for each injected language if one doesn't exist.
        # If a LanguageTree already exists, then add the region.
        for [lang: string, injected: object<InjectedLanguage>] in items(injections)
            const child: object<LanguageTree> = this._AddChild(lang)

            regions->extend(injected.regions)

            for mregion: t.TSMutRegion in values(injected.combined_regions)
                regions->add(util.TSMutRegion2Region(mregion))
            endfor

            seen->add(lang)
        endfor

        # Remove injected languages that have disappeared
        for [lang: string, child: object<LanguageTree>] in items(this._children)
            if seen->index(child._language) == -1
                this._RemoveChild(lang)
            endif
        endfor
    enddef

    # Add a new injected language to "_children" and return it
    def _AddChild(language: string): object<LanguageTree>
        const child: object<LanguageTree> = LanguageTree.newChild(language, this)

        this._children[language] = child
        return child
    enddef

    # Remove an injected language from "_children"
    def _RemoveChild(language: string): void
        this._children->remove(language)
    enddef

    # Return a dictionary containing information about an injection from a query
    # match.
    def _GetInjectionInfo(match: object<query.QueryMatch>): dict<any>
        const md: dict<any> = match.metadata
        var language: string = ""
        var combined: bool = has_key(md, "injection.combined")
        var include_children: bool = has_key(md, "injection.include-children")
        var region: t.TSMutRegion = []

        if has_key(md, "injection.language")
            language = md["injection.language"]
        elseif has_key(md, "injection.self")
            language = this._language
        elseif has_key(md, "injection.parent") && this._parent != null_object
            language = this._parent._language
        endif

        for [idstr: string, nodes: list<t.TSNode>] in items(match.captures)
            var id: number = str2nr(idstr)
            var name: string = this._iquery.GetCapture(id)

            for node: t.TSNode in nodes
                if name == "injection.language"
                    language = tolower(util.GetNodeText(node, this._source))
                elseif name == "injection.content"
                    # Get range of node and add it to region
                    var c_md: dict<any> = has_key(md, id) ? md[id] : {}

                    region += this._GetNodeRanges(node, c_md, include_children)
                endif
            endfor
        endfor

        return {
            language: language,
            combined: combined,
            region: region
        }
    enddef

    # Get the ranges of the given node. If "include_children" is true, then
    # don't exclude child nodes from the range.
    def _GetNodeRanges(node: t.TSNode, capture_metadata: dict<any>, 
            include_children: bool): list<t.TSRange>
        var range: t.TSRange = node.range
        var child_count: number = node.named_child_count

        if include_children || child_count == 0
            return [range]
        endif

        var ranges: list<t.TSRange> = []

        var slnum: number = range[0][0]
        var scol: number = range[0][1]
        var sbyte: number = range[1]

        var elnum: number = range[2][0]
        var ecol: number = range[2][1]
        var ebyte: number = range[3]

        # Go through each child node and mask out their ranges from ours.
        for i in range(child_count)
            var c_range: t.TSRange = tsnode_child(node, i, true).range

            var c_slnum: number = c_range[0][0]
            var c_scol: number = c_range[0][1]
            var c_sbyte: number = c_range[1]

            var c_elnum: number = c_range[2][0]
            var c_ecol: number = c_range[2][1]
            var c_ebyte: number = c_range[3]

            # If the child start position is greater than the current start
            # position, then put the range into the list
            if c_slnum > slnum || c_scol > scol
                ranges->add(((slnum, scol), sbyte, (c_slnum, c_scol), c_sbyte))
            endif

            # Set the new start position to be the end of the child position,
            # essentially skipping over the child range.
            slnum = c_elnum
            scol = c_ecol
            sbyte = c_ebyte
        endfor

        if elnum > slnum || ecol > scol
            ranges->add(((slnum, scol), sbyte, (elnum, ecol), ebyte))
        endif

        return ranges
    enddef

    # Return a list of all child LanguageTrees
    def GetChildren(): list<object<LanguageTree>>
        this.Parse()
        return this._children
    enddef

    # Return a list of the root nodes of all regions
    def GetRoots(): list<t.TSNode>
        this.Parse()

        final ret: list<t.TSNode> = []

        for tree: t.TSTree in this._trees
            ret->add(tree.root)
        endfor

        return ret
    enddef
endclass

# vim: ts=4 sts=4 sw=4 et
