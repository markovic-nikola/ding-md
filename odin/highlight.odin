package ding

// Colours for code in the preview. The Rust version has a grammar for each language; this reads
// words, strings, numbers and comments with one small lexer, told by a table how each language
// spells them, and gives them the same colours.

import "core:strings"
import "core:unicode"

// Longer code than this keeps the rest plain.
HIGHLIGHT_MAX :: 128 * 1024

@(private = "file")
Family :: enum {
	Code,
	Shell,
	Markup,
	Css,
	Data, // keys and values: JSON, YAML, TOML
}

@(private = "file")
Language :: struct {
	tags:       string, // the names a fence can give it
	family:     Family,
	keywords:   string,
	types:      string, // lowercase words that are types all the same
	line, more: string, // what starts a comment to the line's end
	block:      [2]string, // what a longer comment is between
	quotes:     string,
	defines:    string, // the words a function's definition starts with, for its parameters
}

@(private = "file")
C_BLOCK :: [2]string{"/*", "*/"}

@(private = "file")
LANGUAGES := [?]Language {
	{tags = "rust rs", keywords = "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type union unsafe use where while", types = "bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize", line = "//", block = C_BLOCK, quotes = "\"", defines = "fn"},
	{tags = "python py python3", keywords = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield", types = "bool bytes dict float int list object set str tuple", line = "#", quotes = "\"'", defines = "def"},
	{tags = "javascript js jsx mjs cjs typescript ts tsx", keywords = "as async await break case catch class const continue debugger declare default delete do else enum export extends finally for from function get if implements import in instanceof interface let namespace new of private protected public readonly return set static switch throw try type typeof var void while with yield", types = "any bigint boolean never number object string symbol unknown", line = "//", block = C_BLOCK, quotes = "\"'`", defines = "function"},
	{tags = "c h cpp c++ cc hpp cxx objc cuda arduino", keywords = "auto break case catch class const constexpr continue default delete do else enum explicit extern for friend goto if inline namespace new operator override private protected public register return sizeof static struct switch template throw try typedef typename union using virtual volatile while", types = "bool char double float int long short signed size_t ssize_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t unsigned void wchar_t", line = "//", block = C_BLOCK, quotes = "\"'"},
	{tags = "go golang", keywords = "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var", types = "any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr", line = "//", block = C_BLOCK, quotes = "\"'`"},
	{tags = "java kotlin kt scala groovy csharp cs c# dart", keywords = "abstract as assert async await break case catch class companion const continue data def default do else enum extends final finally for foreach fun get goto if implements import in instanceof interface internal is lateinit namespace native new object open operator out override package private protected public readonly record ref return sealed set static struct super suspend switch synchronized throw throws trait transient try using val var virtual volatile when where while with yield", types = "bool boolean byte char decimal double dynamic float int long object sbyte short string uint ulong ushort void", line = "//", block = C_BLOCK, quotes = "\"'", defines = "fun"},
	{tags = "swift", keywords = "as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func guard if import in init inout internal is lazy let mutating open operator override private protocol public repeat rethrows return some static struct subscript switch throw throws try typealias var weak where while", line = "//", block = C_BLOCK, quotes = "\"", defines = "func"},
	{tags = "php", keywords = "abstract and array as break case catch class clone const continue declare default do echo else elseif enum extends final finally fn for foreach function global if implements include instanceof interface isset match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while yield", types = "bool float int iterable mixed object string void", line = "//", more = "#", block = C_BLOCK, quotes = "\"'", defines = "function fn"},
	{tags = "ruby rb", keywords = "alias and begin break case class def do else elsif end ensure for if in module next not or redo require rescue retry return super then undef unless until when while yield", line = "#", quotes = "\"'`", defines = "def"},
	{tags = "lua", keywords = "and break do else elseif end for function goto if in local not or repeat return then until while", line = "--", block = {"--[[", "]]"}, quotes = "\"'", defines = "function"},
	{tags = "odin", keywords = "asm auto_cast bit_set break case cast context continue defer distinct do dynamic else enum fallthrough for foreign if import in map matrix not_in or_break or_continue or_else or_return package proc return struct switch transmute typeid union using when where", types = "any b8 b16 b32 b64 bool byte cstring f16 f32 f64 i8 i16 i32 i64 i128 int rawptr rune string u8 u16 u32 u64 u128 uint uintptr", line = "//", block = C_BLOCK, quotes = "\"'`", defines = "proc"},
	{tags = "zig", keywords = "align allowzero and anytype asm async await break catch comptime const continue defer else enum errdefer error export extern fn for if inline noalias orelse or packed pub resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile while", types = "anyerror bool f32 f64 i8 i16 i32 i64 isize noreturn type u8 u16 u32 u64 usize void", line = "//", quotes = "\"'", defines = "fn"},
	{tags = "haskell hs elm ocaml ml fsharp fs elixir ex exs erlang nix r julia jl clojure clj lisp scheme", keywords = "begin case class def defmodule defp deriving do else elseif end for fun function if import in infix inherit instance let match module mutable newtype of open rec return struct then type val when where while with", line = "--", more = "#", block = {"{-", "-}"}, quotes = "\""},
	{tags = "sql postgres postgresql mysql sqlite plsql", keywords = "add all alter as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full group having if index inner insert into join key left limit offset on order outer primary references returning right rollback select set table then transaction trigger truncate union unique update using values view when where with", types = "bigint blob boolean char date decimal float int integer json jsonb numeric real serial smallint text timestamp uuid varchar", line = "--", block = C_BLOCK, quotes = "'\""},
	{tags = "bash sh zsh shell shellscript console fish makefile make dockerfile docker powershell ps1", family = .Shell, keywords = "case do done elif else esac export fi for function if in local readonly return select then until while FROM RUN CMD COPY ADD ENV ARG ENTRYPOINT EXPOSE LABEL USER VOLUME WORKDIR", line = "#", quotes = "\"'`"},
	{tags = "html xml svg vue svelte astro xhtml", family = .Markup},
	{tags = "css scss sass less", family = .Css, line = "//", block = C_BLOCK, quotes = "\"'"},
	{tags = "json jsonc json5", family = .Data, line = "//", block = C_BLOCK, quotes = "\"'"},
	{tags = "yaml yml toml ini conf cfg properties env", family = .Data, line = "#", more = ";", quotes = "\"'"},
}

// Fences that say there is nothing to colour. Any other unknown name is read as code of some kind.
@(private = "file")
PLAIN_TAGS :: "text txt plain plaintext logs log raw none output ansi diff patch markdown md"

@(private = "file")
has_word :: proc(words, word: string) -> bool {
	rest := words
	for w in strings.split_iterator(&rest, " ") {
		if w == word do return true
	}
	return false
}

is_diff :: proc(tag: string) -> bool {
	return tag == "diff" || tag == "patch"
}

// Colours `code`, in the language its fence names; `styles` has one entry for each byte.
highlight :: proc(tag, code: string, styles: []Style) {
	name := strings.to_lower(tag, context.temp_allocator)
	if name == "" || has_word(PLAIN_TAGS, name) do return
	language := LANGUAGES[3]
	for l in LANGUAGES do if has_word(l.tags, name) do language = l
	lexer := Lexer{language, code[:min(len(code), HIGHLIGHT_MAX)], styles, 0}
	switch language.family {
	case .Code, .Shell:
		lex_code(&lexer)
	case .Markup:
		lex_markup(&lexer)
	case .Css:
		lex_css(&lexer)
	case .Data:
		lex_data(&lexer)
	}
}

@(private = "file")
Lexer :: struct {
	using language: Language,
	code:           string,
	styles:         []Style,
	at:             int,
}

@(private = "file")
take :: proc(l: ^Lexer, end: int, tone: Tone) {
	hi := clamp(end, l.at, len(l.code))
	set_tone(l.styles[l.at:hi], tone)
	l.at = hi
}

@(private = "file")
rest :: proc(l: ^Lexer) -> string {
	return l.code[l.at:]
}

// The end of what starts here and closes with `close`.
@(private = "file")
until :: proc(l: ^Lexer, from: int, close: string) -> int {
	if i := strings.index(l.code[min(from, len(l.code)):], close); i >= 0 do return from + i + len(close)
	return len(l.code)
}

@(private = "file")
line_stop :: proc(l: ^Lexer) -> int {
	return line_end(l.code, l.at)
}

@(private = "file")
is_name :: proc(r: rune) -> bool {
	return r == '_' || r == '$' || unicode.is_letter(r) || unicode.is_digit(r)
}

@(private = "file")
name_end :: proc(l: ^Lexer, dashes := false) -> int {
	i := l.at
	for i < len(l.code) && (is_name(rune_at(l.code, i)) || dashes && l.code[i] == '-') do i = next_rune(l.code, i)
	return i
}

// The next byte that isn't a space, from `at`, or 0.
@(private = "file")
next_byte :: proc(l: ^Lexer, at: int) -> (b: u8, i: int) {
	i = at
	for i < len(l.code) && (l.code[i] == ' ' || l.code[i] == '\t') do i += 1
	return l.code[i] if i < len(l.code) else 0, i
}

@(private = "file")
take_comment :: proc(l: ^Lexer) -> bool {
	r := rest(l)
	if l.block[0] != "" && strings.has_prefix(r, l.block[0]) {
		take(l, until(l, l.at + len(l.block[0]), l.block[1]), .Comment)
		return true
	}
	for start in ([2]string{l.line, l.more}) {
		if start == "" || !strings.has_prefix(r, start) do continue
		// In a shell or a data file, # inside a word is part of it.
		if l.family != .Code && l.at > 0 && !unicode.is_space(rune(l.code[l.at - 1])) do continue
		take(l, line_stop(l), .Comment)
		return true
	}
	return false
}

@(private = "file")
take_string :: proc(l: ^Lexer, tone := Tone.String) -> bool {
	quote := l.code[l.at]
	if strings.index_byte(l.quotes, quote) < 0 do return false
	if triple := strings.repeat(l.code[l.at:l.at + 1], 3, context.temp_allocator); quote != '`' && strings.has_prefix(rest(l), triple) {
		take(l, until(l, l.at + 3, triple), tone)
		return true
	}
	// Past the closing quote; an open one runs to the line's end, except for a template.
	take(l, l.at + 1, tone)
	for l.at < len(l.code) {
		c := l.code[l.at]
		switch {
		case c == quote:
			take(l, l.at + 1, tone)
			return true
		case c == '\n' && quote != '`':
			return true
		case c == '\\' && !(l.family == .Shell && quote == '\''):
			take(l, next_rune(l.code, l.at + 1), .Number if tone == .String else tone)
		case c == '$' && strings.has_prefix(rest(l), "${") && (quote == '`' || l.family == .Shell && quote == '"'):
			end := until(l, l.at, "}")
			take(l, l.at + 2, .Keyword)
			take(l, end - 1, .Variable)
			take(l, end, .Keyword)
		case c == '$' && l.family == .Shell && quote == '"':
			take(l, l.at + 1, .Variable)
			take(l, name_end(l), .Variable)
		case:
			take(l, next_rune(l.code, l.at), tone)
		}
	}
	return true
}

@(private = "file")
take_number :: proc(l: ^Lexer) -> bool {
	c := l.code[l.at]
	if c < '0' || c > '9' do return false
	i := l.at
	for i < len(l.code) {
		d := l.code[i]
		sign := (d == '+' || d == '-') && (l.code[i - 1] == 'e' || l.code[i - 1] == 'E') && !strings.has_prefix(rest(l), "0x")
		point := d == '.' && i + 1 < len(l.code) && l.code[i + 1] >= '0' && l.code[i + 1] <= '9'
		if !(is_name(rune(d)) || i > l.at && (sign || point)) do break
		i += 1
	}
	take(l, i, .Number)
	return true
}

@(private = "file")
is_operator :: proc(c: u8) -> bool {
	return strings.index_byte("+-*/%=<>!&|^~?@", c) >= 0
}

@(private = "file")
is_type_name :: proc(word: string) -> bool {
	if !unicode.is_upper(rune_at(word, 0)) do return false
	for r in word do if unicode.is_lower(r) do return true
	return len(word) == 1
}

@(private = "file")
lex_code :: proc(l: ^Lexer) {
	previous := "" // the word or mark before, spaces apart
	defining := false // a function's name comes next, or its parameters
	depth := -1 // inside a definition's parentheses, how deep
	command := true // in a shell, whether a command's name comes next
	sql := has_word(l.tags, "sql")
	for l.at < len(l.code) {
		c := l.code[l.at]
		start := l.at
		switch {
		case c == '\n':
			command = true
			l.at += 1
			continue
		case c == ' ' || c == '\t' || c == '\r':
			l.at += 1
			continue
		case take_comment(l):
			continue
		case c == '#' && l.family == .Code:
			// The C preprocessor, or a Rust attribute.
			if strings.has_prefix(rest(l), "#[") || strings.has_prefix(rest(l), "#!") {
				take(l, l.at + 1, .Attribute)
				if l.at < len(l.code) && l.code[l.at] == '[' {
					take(l, l.at + 1, .Punctuation)
					take(l, name_end(l), .Attribute)
				}
			} else {
				take(l, l.at + 1, .Keyword)
				word := l.at
				take(l, name_end(l), .Keyword)
				if next, i := next_byte(l, l.at); l.code[word:l.at] == "include" && next == '<' {
					l.at = i
					take(l, min(until(l, i, ">"), line_stop(l)), .String)
				}
			}
			continue
		case c == '/' && has_word(l.tags, "js") && starts_regex(previous):
			i := l.at + 1
			for i < len(l.code) && l.code[i] != '/' && l.code[i] != '\n' do i += 2 if l.code[i] == '\\' else 1
			if i < len(l.code) && l.code[i] == '/' {
				l.at = start
				take(l, i + 1, .Regex)
				take(l, name_end(l), .Regex)
				previous = "0"
				continue
			}
			take(l, l.at + 1, .Operator)
		case has_word(l.tags, "rust") && c == '\'':
			// A character, or a lifetime.
			if end := strings.index_byte(l.code[l.at + 1:min(l.at + 12, len(l.code))], '\''); end > 0 && !(end > 1 && l.code[l.at + 1] != '\\' && l.code[l.at + 1] < 0x80) {
				take(l, l.at + 2 + end, .String)
			} else {
				take(l, l.at + 1, .Number)
				take(l, name_end(l), .Number)
			}
		case take_string(l):
			command = false
		case take_number(l):
			command = false
		case is_name(rune_at(l.code, l.at)) || l.family == .Shell && (c == '.' || c == '/' || c == '-'):
			if l.family == .Shell {
				command = shell_word(l, command)
				continue
			}
			word := l.code[l.at:name_end(l)]
			next, i := next_byte(l, l.at + len(word))
			after := l.code[i:]
			folded := strings.to_lower(word, context.temp_allocator) if sql else word
			tone := Tone.Variable
			if len(word) <= 2 && next != 0 && i == l.at + len(word) && (next == '"' || next == '\'') && has_word(l.tags, "python") {
				tone = .String // f"…"
			} else if has_word("self Self this super true false null None True False nil undefined NULL nullptr NaN iota", word) && !(word == "None" && has_word(l.tags, "rust")) {
				tone = .Number
			} else if sql && has_word("and or not in is like null", folded) {
				tone = .Operator
			} else if has_word(l.keywords, folded) && previous != "." {
				tone = .Keyword
				defining = has_word(l.defines, word)
			} else if has_word(l.types, folded) {
				tone = .Type
			} else if depth == 1 && (previous == "(" || previous == "," || previous == "mut" || (previous == "*" || previous == "&") && !is_type_name(word)) {
				tone = .Ink // a parameter
			} else if strings.has_prefix(after, "=>") && !has_word(l.tags, "rust") {
				tone = .Ink
			} else if strings.has_prefix(after, "::") && !is_type_name(word) {
				tone = .Number // a namespace
			} else if is_type_name(word) && !(next == '(' && (has_word("Ok Err Some", word) || defining || previous == ".")) {
				tone = .Type
			} else if next == '(' || strings.has_prefix(after, "!(") || strings.has_prefix(after, "![") {
				tone = .Number if len(word) > 1 && word == strings.to_upper(word, context.temp_allocator) else .Function
			} else if len(word) > 1 && word == strings.to_upper(word, context.temp_allocator) && unicode.is_letter(rune_at(word, 0)) && !sql {
				tone = .Number // a constant
			} else if previous == "." || previous == ":" && l.at > 1 && l.code[l.at - 2] == ':' {
				tone = .Property
			}
			take(l, l.at + len(word), tone)
		case is_operator(c):
			take(l, l.at + 1, .Operator)
			if c == '|' || c == '&' do command = true
		case:
			take(l, next_rune(l.code, l.at), .Punctuation)
			switch c {
			case ';':
				command = true
			case '(':
				if depth >= 0 || defining do depth = max(depth, 0) + 1
				defining = false
			case ')':
				depth = -1 if depth <= 1 else depth - 1
			}
		}
		previous = l.code[start:l.at]
	}

	// Whether a / here opens a regular expression rather than dividing.
	starts_regex :: proc(previous: string) -> bool {
		if previous == "" || previous == "return" do return true
		return strings.index_byte("(,=:[!&|?{};+", previous[len(previous) - 1]) >= 0
	}
}

// One word of a shell's line; returns whether a command's name still comes next.
@(private = "file")
shell_word :: proc(l: ^Lexer, command: bool) -> bool {
	i := l.at
	for i < len(l.code) && (is_name(rune_at(l.code, i)) || strings.index_byte("./-:~+", l.code[i]) >= 0) do i = next_rune(l.code, i)
	word := l.code[l.at:max(i, l.at + 1)]
	assigns := i < len(l.code) && l.code[i] == '='
	switch {
	case has_word(l.keywords, word):
		take(l, i, .Keyword)
		return has_word("do then else if elif while until export", word)
	case assigns:
		take(l, i, .Variable)
		take(l, i + 1, .Operator)
		return false
	case command && word[0] != '$' && word[0] != '-':
		take(l, l.at + len(word), .Function)
	case:
		take(l, l.at + len(word), .Variable)
	}
	return false
}

@(private = "file")
lex_markup :: proc(l: ^Lexer) {
	l.quotes = "\"'"
	in_tag := false
	for l.at < len(l.code) {
		c := l.code[l.at]
		switch {
		case strings.has_prefix(rest(l), "<!--"):
			take(l, until(l, l.at, "-->"), .Comment)
		case !in_tag && c == '<':
			take(l, l.at + 1, .Punctuation)
			for l.at < len(l.code) && strings.index_byte("/!?", l.code[l.at]) >= 0 do take(l, l.at + 1, .Punctuation)
			take(l, name_end(l, dashes = true), .Keyword)
			in_tag = true
		case in_tag && (c == '>' || c == '/' || c == '?'):
			in_tag = c != '>'
			take(l, l.at + 1, .Punctuation)
		case in_tag && take_string(l):
		case in_tag && is_name(rune_at(l.code, l.at)):
			take(l, name_end(l, dashes = true), .Attribute)
		case in_tag:
			take(l, next_rune(l.code, l.at), .Punctuation)
		case c == '&':
			end := strings.index_byte(rest(l), ';')
			take(l, l.at + (end + 1 if end > 0 && end < 10 else 1), .Number if end > 0 && end < 10 else .Ink)
		case:
			l.at = next_rune(l.code, l.at)
		}
	}
}

@(private = "file")
lex_css :: proc(l: ^Lexer) {
	depth := 0
	in_value := false
	for l.at < len(l.code) {
		c := l.code[l.at]
		switch {
		case take_comment(l), take_string(l):
		case c == '{' || c == '}':
			depth += 1 if c == '{' else -1
			in_value = false
			take(l, l.at + 1, .Punctuation)
		case c == ';':
			in_value = false
			take(l, l.at + 1, .Punctuation)
		case c == '@':
			take(l, l.at + 1, .Keyword)
			take(l, name_end(l, dashes = true), .Keyword)
		case in_value && c == '#':
			take(l, l.at + 1, .Number)
			take(l, name_end(l), .Number)
		case !in_value && (c == '.' || c == '#'):
			tone := Tone.Attribute if c == '.' else .Function
			take(l, l.at + 1, tone)
			take(l, name_end(l, dashes = true), tone)
		case in_value && take_number(l):
			if l.at < len(l.code) && l.code[l.at] == '%' do take(l, l.at + 1, .Number)
		case is_name(rune_at(l.code, l.at)) || c == '-':
			end := max(name_end(l, dashes = true), l.at + 1)
			next, _ := next_byte(l, end)
			switch {
			case in_value:
				take(l, end, .Function if next == '(' else .Variable)
			case depth > 0 && next == ':':
				take(l, end, .Property)
			case:
				take(l, end, .Keyword)
			}
		case c == ':':
			in_value = depth > 0
			take(l, l.at + 1, .Punctuation)
			// Outside the braces, what follows is a state such as :hover.
			for !in_value && l.at < len(l.code) && l.code[l.at] == ':' do take(l, l.at + 1, .Punctuation)
			if !in_value do take(l, name_end(l, dashes = true), .Operator)
		case unicode.is_space(rune(c)):
			l.at += 1
		case:
			take(l, next_rune(l.code, l.at), .Punctuation)
		}
	}
}

@(private = "file")
lex_data :: proc(l: ^Lexer) {
	json := has_word(l.tags, "json")
	yaml := has_word(l.tags, "yaml")
	fresh := true // at a line's start, where a key can be
	for l.at < len(l.code) {
		c := l.code[l.at]
		switch {
		case c == '\n':
			fresh = true
			l.at += 1
		case unicode.is_space(rune(c)):
			l.at += 1
		case take_comment(l):
		case c == '"' || c == '\'':
			start := l.at
			take_string(l)
			if next, _ := next_byte(l, l.at); next == ':' || next == '=' && fresh do set_tone(l.styles[start:l.at], .Property)
			fresh = false
		case yaml && fresh && c == '[' && !json && is_section(l):
			take(l, l.at + 1, .Punctuation)
			take(l, max(line_stop(l) - 1, l.at), .Property)
			take(l, l.at + 1, .Punctuation)
		case !json && is_word_start(l):
			// To the key's end, or the value's.
			end := l.at
			for end < len(l.code) && strings.index_byte("\n:=,[]{}#\"'", l.code[end]) < 0 do end += 1
			for end > l.at && l.code[end - 1] == ' ' do end -= 1
			next, _ := next_byte(l, end)
			word := l.code[l.at:end]
			switch {
			case next == ':' || next == '=' && fresh:
				take(l, end, .Property)
			case has_word("true false null yes no on off", word):
				take(l, end, .Number)
			case strings.trim_left(word, "0123456789.-_+eExX") == "" && strings.contains_any(word, "0123456789"):
				take(l, end, .Number)
			case:
				take(l, end, .String)
			}
			fresh = false
		case take_number(l):
		case is_name(rune(c)):
			take(l, name_end(l), .Number)
		case:
			// In YAML, a list's dash leaves room for a key.
			if c != '-' do fresh = false
			take(l, next_rune(l.code, l.at), .Punctuation)
		}
	}

	is_section :: proc(l: ^Lexer) -> bool {
		line := strings.trim_space(l.code[l.at:line_stop(l)])
		return strings.has_suffix(line, "]") && !strings.contains(line, ",")
	}
	is_word_start :: proc(l: ^Lexer) -> bool {
		r := rune_at(l.code, l.at)
		return is_name(r) || r == '/' || r == '.' || r == '~' || r == '*' || r == '&'
	}
}
