# Direct-to-wasm (experimental, blocked)

Compiling the planner straight to WasmGC with a vendored fork of
[WasmTarget.jl](https://github.com/GroupTherapyOrg/WasmTarget.jl) (`vendor/WasmTarget.jl`, upstream 031bd16c).

Status: WasmTarget supports Julia 1.12/1.13. The fork loads on 1.14-beta (moved Base internals,
`InferenceCache`, `_findall`, `typeinf_ext_toplevel`'s return, macro-expansion stack frames;
load-time audits made soft), but compiling even `add(::Int32, ::Int32)` fails: 1.14 gives types
new kinds (`Type{T}` is a `TypeEq`, a constant type infers as `Core.TypeEgal{T}`), where
WasmTarget assumes `DataType`. Next step: build with Julia 1.13 instead.
