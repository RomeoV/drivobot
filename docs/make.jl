# Builds the docs into docs/build; CI copies them into the Pages site under /docs/.
#     julia --project=docs docs/make.jl
using Documenter, DocumenterCitations, RaceLine

include(joinpath(@__DIR__, "figures.jl"))   # every image, from the code, into src/assets

bib = CitationBibliography(joinpath(@__DIR__, "src", "refs.bib"); style = :authoryear)

makedocs(
    plugins = [bib], sitename = "drivobot", modules = [RaceLine], remotes = nothing, checkdocs = :none,
    format = Documenter.HTML(prettyurls = true, edit_link = nothing, repolink = "https://github.com/RomeoV/drivobot",
                             canonical = "https://romeov.github.io/drivobot/docs/", inventory_version = "0.1"),
    pages = [
        "Overview" => "index.md",
        "Tech stack" => "stack.md",
        "Track model" => "track.md",
        "Formulations" => [
            "The NLP" => "formulations/nlp.md",
            "The SCP" => "formulations/scp.md",
            "Objectives" => "formulations/objectives.md",
            "Convex vs NLP" => "formulations/convex.md",
            "What racing teams use" => "formulations/racing.md",
        ],
        "Performance" => "performance.md",
        "Trimming and vendored patches" => "trimming.md",
        "Direct to WebAssembly" => "wasm.md",
        "API" => "api.md",
        "References" => "references.md",
    ])
