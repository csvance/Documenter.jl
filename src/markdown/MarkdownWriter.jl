"""
A module for rendering `Document` objects to Markdown.

# Keywords

[`MarkdownWriter`](@ref) uses the following additional keyword arguments that can be passed to
[`makedocs`](@ref Documenter.makedocs): `sitename`.

**`sitename`** is the site's title displayed at the top of the combined output file (if
`combined = true`).

"""
module MarkdownWriter

import ...Documenter: Documenter
using MarkdownAST: MarkdownAST, Node

"""
    Documenter.MarkdownDoc(; kwargs...)

Output format specifier that results in Markdown output. This format is intended for use
by AI agents and other tools that need to consume documentation in plain Markdown format
without parsing HTML.

Used together with [`makedocs`](@ref Documenter.makedocs), e.g.

```julia
makedocs(
    format = Documenter.MarkdownDoc()
)
```

See [Other Output Formats](@ref) for more information.
"""
struct MarkdownDoc <: Documenter.Writer
    function MarkdownDoc()
        return new()
    end
end

import ..Documenter
import ANSIColoredPrinters

mutable struct Context{I <: IO} <: IO
    io::I
    filename::String # currently active source file
    doc::Documenter.Document
    depth::Int
end
Context(io, doc) = Context{typeof(io)}(io, "", doc, 1)

_print(c::Context, args...) = Base.print(c.io, args...)
_println(c::Context, args...) = Base.println(c.io, args...)
_print(io, args...) = Base.print(io, args...)

function render(doc::Documenter.Document, settings::MarkdownDoc = MarkdownDoc())
    @info "MarkdownWriter: creating Markdown files."
    for (src, page) in doc.blueprint.pages
        if get(page.globals.meta, :IgnorePage, :none) === :markdown
            continue
        end
        open(page.build, "w") do io
            context = Context(io, doc)
            context.filename = page.source
            markdown(context, page.mdast.children; toplevel = true)
        end
    end
    return
end

# A few of the nodes are printed differently depending on whether they appear
# as the top-level blocks of a page, or somewhere deeper in the AST.
istoplevel(n::Node) = !isnothing(n.parent) && isa(n.parent.element, MarkdownAST.Document)

markdown(io::Context, node::Node) = markdown(io, node, node.element)
markdown(io::Context, node::Node, e) = error("$(typeof(e)) not implemented in MarkdownWriter: $e")

function markdown(io::Context, children; toplevel = false)
    @assert eltype(children) <: MarkdownAST.Node
    for node in children
        otherelement = !isa(node.element, NoExtraTopLevelNewlines)
        toplevel && otherelement && _println(io)
        markdown(io, node)
        toplevel && otherelement && _println(io)
    end
    return
end

const NoExtraTopLevelNewlines = Union{
    Documenter.AnchoredHeader,
    Documenter.ContentsNode,
    Documenter.DocsNode,
    Documenter.DocsNodesBlock,
    Documenter.EvalNode,
    Documenter.IndexNode,
    Documenter.MetaNode,
}

function markdown(io::Context, node::Node, ah::Documenter.AnchoredHeader)
    markdown(io, node.children; toplevel = istoplevel(node))
    return
end

## Documentation Nodes.

function markdown(io::Context, node::Node, ::Documenter.DocsNodesBlock)
    return markdown(io, node.children; toplevel = istoplevel(node))
end

function markdown(io::Context, node::Node, docs::Documenter.DocsNode)
    _println(io, "```")
    _print(io, Documenter.bindingstring(docs.object.binding))
    _println(io, " — ", Documenter.doccat(docs.object), ".")
    _println(io, "```\n")
    markdowndoc(io, node)
    return
end

function markdowndoc(io::Context, node::Node)
    @assert node.element isa Documenter.DocsNode
    for (docstringast, result) in zip(node.element.mdasts, node.element.results)
        _println(io)
        markdown(io, docstringast.children)
        _println(io)
        url = Documenter.source_url(io.doc, result)
        if url !== nothing
            _println(io, "\n[source]($url)\n")
        end
    end
    return
end

## Index, Contents, and Eval Nodes.

function markdown(io::Context, node::Node, index::Documenter.IndexNode)
    isempty(index.elements) && (_println(io); return)
    for (object, _, page, mod, cat) in index.elements
        text = Documenter.bindingstring(object.binding)
        _println(io, "- `", text, "`")
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, contents::Documenter.ContentsNode)
    isempty(contents.elements) && (_println(io); return)
    for (count, path, anchor) in contents.elements
        @assert length(anchor.node.children) == 1
        header = first(anchor.node.children)
        level = header.element.level
        level = level - contents.mindepth + 1
        level < 1 && continue
        indent = "  " ^ (level - 1)
        _print(io, indent, "- ")
        markdown(io, header.children)
        _println(io)
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, evalnode::Documenter.EvalNode)
    if evalnode.result !== nothing
        markdown(io, evalnode.result.children; toplevel = true)
    end
    return
end

# Select the "best" representation for Markdown output.
using Base64: base64decode

markdown(io::Context, node::Node, ::Documenter.MultiOutput) = markdown(io, node.children)

function markdown(io::Context, node::Node, moe::Documenter.MultiOutputElement)
    return Base.invokelatest(markdown, io, node, moe.element)
end

function markdown(io::Context, ::Node, d::Dict{MIME, Any})
    if haskey(d, MIME"text/markdown"())
        _println(io, d[MIME"text/markdown"()])
    elseif haskey(d, MIME"text/latex"())
        content = d[MIME"text/latex"()]
        _println(io, "\$\$")
        _print(io, content)
        endswith(content, "\n") || _println(io)
        _println(io, "\$\$")
    elseif haskey(d, MIME"text/plain"())
        text = d[MIME"text/plain"()]
        out = repr(MIME"text/plain"(), ANSIColoredPrinters.PlainTextPrinter(IOBuffer(text)))
        _println(io, "```")
        _print(io, out)
        endswith(out, "\n") || _println(io)
        _println(io, "```\n")
    else
        error("this should never happen.")
    end
    return nothing
end

## Basic Nodes. AKA: any other content that hasn't been handled yet.

function markdown(io::Context, node::Node, heading::MarkdownAST.Heading)
    N = heading.level
    level = min(io.depth + N - 1, 6)
    _print(io, "#" ^ level, " ")
    markdown(io, node.children)
    _println(io, "\n")
    return
end

function markdown(io::Context, node::Node, code::MarkdownAST.CodeBlock)
    language = Documenter.codelang(code.info)
    _println(io, "```", language)
    _print(io, code.code)
    endswith(code.code, "\n") || _println(io)
    _println(io, "```\n")
    return
end

markdown(io::Context, node::Node, mcb::Documenter.MultiCodeBlock) = markdown(io, node, join_multiblock(node))

function join_multiblock(node::Node)
    @assert node.element isa Documenter.MultiCodeBlock
    io = IOBuffer()
    codeblocks = [n.element::MarkdownAST.CodeBlock for n in node.children]
    for (i, thing) in enumerate(codeblocks)
        print(io, thing.code)
        if i != length(codeblocks)
            println(io)
            if findnext(x -> x.info == node.element.language, codeblocks, i + 1) == i + 1
                println(io)
            end
        end
    end
    return MarkdownAST.CodeBlock(node.element.language, String(take!(io)))
end

function markdown(io::Context, node::Node, code::MarkdownAST.Code)
    _print(io, "`", code.code, "`")
    return
end

function markdown(io::Context, node::Node, ::MarkdownAST.Paragraph)
    markdown(io, node.children)
    _println(io, "\n")
    return
end

function markdown(io::Context, node::Node, ::MarkdownAST.BlockQuote)
    buf = IOBuffer()
    ctx = Context(buf, io.doc)
    ctx.filename = io.filename
    ctx.depth = io.depth
    markdown(ctx, node.children)
    content = String(take!(buf))
    for line in split(rstrip(content), '\n')
        _println(io, "> ", line)
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, md::MarkdownAST.Admonition)
    _println(io, "!!! ", lowercase(md.category), " \"", md.title, "\"")
    buf = IOBuffer()
    ctx = Context(buf, io.doc)
    ctx.filename = io.filename
    ctx.depth = io.depth
    markdown(ctx, node.children)
    content = String(take!(buf))
    for line in split(rstrip(content), '\n')
        _println(io, "    ", line)
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, f::MarkdownAST.FootnoteDefinition)
    _print(io, "[^", f.id, "]: ")
    markdown(io, node.children)
    _println(io)
    return
end

function markdown(io::Context, node::Node, list::MarkdownAST.List)
    # TODO: MarkdownAST doesn't support lists starting at arbitrary numbers
    isordered = (list.type === :ordered)
    for (n, item) in enumerate(node.children)
        if isordered
            _print(io, "$n. ")
        else
            _print(io, "- ")
        end
        buf = IOBuffer()
        ctx = Context(buf, io.doc)
        ctx.filename = io.filename
        ctx.depth = io.depth
        markdown(ctx, item.children)
        content = rstrip(String(take!(buf)))
        lines = split(content, '\n')
        _println(io, lines[1])
        for line in lines[2:end]
            _println(io, "  ", line)
        end
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, ::MarkdownAST.ThematicBreak)
    _println(io, "\n---\n")
    return
end

function markdown(io::Context, node::Node, math::MarkdownAST.DisplayMath)
    # Include raw LaTeX — cannot be rendered in plain Markdown but is preserved for readers
    _println(io, "\$\$")
    _print(io, math.math)
    endswith(math.math, "\n") || _println(io)
    _println(io, "\$\$")
    return
end

function markdown(io::Context, node::Node, table::MarkdownAST.Table)
    rows = MarkdownAST.tablerows(node)
    spec = table.spec
    for (i, row) in enumerate(rows)
        _print(io, "| ")
        for (j, cell) in enumerate(row.children)
            j > 1 && _print(io, " | ")
            buf = IOBuffer()
            ctx = Context(buf, io.doc)
            ctx.filename = io.filename
            ctx.depth = io.depth
            markdown(ctx, cell.children)
            _print(io, rstrip(String(take!(buf))))
        end
        _println(io, " |")
        if i === 1
            _print(io, "|")
            for s in spec
                align = s == :left ? " :--- |" :
                        s == :right ? " ---: |" :
                        s == :center ? " :---: |" : " --- |"
                _print(io, align)
            end
            _println(io)
        end
    end
    _println(io)
    return
end

function markdown(io::Context, node::Node, raw::Documenter.RawNode)
    raw.name === :markdown && _println(io, "\n", raw.text, "\n")
    return
end

# Inline Elements.

function markdown(io::Context, node::Node, e::MarkdownAST.Text)
    _print(io, e.text)
    return
end

function markdown(io::Context, node::Node, e::MarkdownAST.Strong)
    _print(io, "**")
    markdown(io, node.children)
    _print(io, "**")
    return
end

function markdown(io::Context, node::Node, e::MarkdownAST.Emph)
    _print(io, "_")
    markdown(io, node.children)
    _print(io, "_")
    return
end

function markdown(io::Context, node::Node, ::MarkdownAST.Strikethrough)
    _print(io, "~~")
    markdown(io, node.children)
    _print(io, "~~")
    return
end

function markdown(io::Context, ::Node, html::MarkdownAST.HTMLBlock)
    # Pass through raw HTML blocks (many Markdown renderers support inline HTML)
    _println(io, html.html)
    return
end

function markdown(io::Context, ::Node, html::MarkdownAST.HTMLInline)
    _print(io, html.html)
    return
end

function markdown(io::Context, node::Node, image::Documenter.LocalImage)
    _print(io, "![")
    markdown(io, node.children)
    _print(io, "](", image.path, ")")
    return
end

function markdown(io::Context, node::Node, image::MarkdownAST.Image)
    _print(io, "![")
    markdown(io, node.children)
    _print(io, "](", image.destination)
    isempty(image.title) || _print(io, " \"", image.title, "\"")
    _print(io, ")")
    return
end

function markdown(io::Context, node::Node, f::MarkdownAST.FootnoteLink)
    _print(io, "[^", f.id, "]")
    return
end

function markdown(io::Context, node::Node, link::Documenter.PageLink)
    _print(io, "[")
    markdown(io, node.children)
    href = isempty(link.fragment) ? link.page.build : "$(link.page.build)#$(link.fragment)"
    _print(io, "](", href, ")")
    return
end

function markdown(io::Context, node::Node, link::Documenter.LocalLink)
    _print(io, "[")
    markdown(io, node.children)
    href = isempty(link.fragment) ? link.path : "$(link.path)#$(link.fragment)"
    _print(io, "](", href, ")")
    return
end

function markdown(io::Context, node::Node, link::MarkdownAST.Link)
    _print(io, "[")
    markdown(io, node.children)
    _print(io, "](", link.destination)
    isempty(link.title) || _print(io, " \"", link.title, "\"")
    _print(io, ")")
    return
end

function markdown(io::Context, node::Node, math::MarkdownAST.InlineMath)
    # Include raw LaTeX — cannot be rendered in plain Markdown but is preserved for readers
    _print(io, "\$", math.math, "\$")
    return
end

# Metadata Nodes get dropped from the final output for every format but are needed throughout
# rest of the build and so we just leave them in place and print a blank line in their place.
markdown(io::Context, node::Node, ::Documenter.MetaNode) = _println(io)

# In the original AST, SetupNodes were just mapped to empty Markdown.MD() objects.
markdown(io::Context, node::Node, ::Documenter.SetupNode) = nothing

function markdown(io::Context, node::Node, value::MarkdownAST.JuliaValue)
    message =
    """
    Unexpected Julia interpolation in the Markdown. This probably means that you have an
    unbalanced or un-escaped \$ in the text.

    To write the dollar sign, escape it with `\\\$`

    This is in file $(io.filename), and we were given the value:

    `$(value.ref)` which is of type `$(typeof(value.ref))`
    """
    if io.doc.user.treat_markdown_warnings_as_error
        error(message)
    else
        @warn(message)
    end
    return _print(io, string(value.ref))
end

# Two trailing spaces in Markdown produce a hard line break.
markdown(io::Context, node::Node, ::MarkdownAST.LineBreak) = _println(io, "  ")

# A soft break is just a space in rendered output.
markdown(io::Context, node::Node, ::MarkdownAST.SoftBreak) = _print(io, " ")

end
