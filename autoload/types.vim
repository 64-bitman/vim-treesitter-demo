vim9script

export type TSParser = opaque<TSParser>
export type TSTree = opaque<TSTree>
export type TSNode = opaque<TSNode>
export type TSQuery = opaque<TSQuery>
export type TSQueryCursor = opaque<TSQueryCursor>
export type TSQueryMatch = opaque<TSQueryMatch>

export type TSPoint = tuple<number, number>
export type TSRange = tuple<TSPoint, number, TSPoint, number>
