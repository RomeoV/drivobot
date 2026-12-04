// Shared by the diagrams: page, colours, and curves given as functions t ↦ (x, y).
#import "@preview/cetz:0.5.3"
#let setup(body) = {
  set page(width: auto, height: auto, margin: 8pt, fill: white)
  set text(size: 10pt)
  scale(140%, reflow: true, body)
}
#let track-fill = luma(232)
#let border = luma(120)
#let centre = luma(110)
#let line-col = rgb("#1f5fbf")   // the racing line
#let vec-col = rgb("#c2410c")    // vectors
#let ok-col = rgb("#15803d")
#let bad-col = rgb("#b91c1c")
#let arrow = (end: "stealth", fill: auto, scale: 0.8)

#let samples(f, a, b, n: 80) = range(n + 1).map(i => f(a + (b - a) * i / n))
#let unit-normal(f, t) = {
  let h = 1e-4
  let (x1, y1) = f(t - h)
  let (x2, y2) = f(t + h)
  let l = calc.sqrt(calc.pow(x2 - x1, 2) + calc.pow(y2 - y1, 2))
  (-(y2 - y1) / l, (x2 - x1) / l)
}
#let unit-tangent(f, t) = { let (nx, ny) = unit-normal(f, t); (ny, -nx) }
#let offset(f, t, d) = { let (x, y) = f(t); let (nx, ny) = unit-normal(f, t); (x + d * nx, y + d * ny) }
#let add(p, q, s: 1) = (p.at(0) + s * q.at(0), p.at(1) + s * q.at(1))
// The band of half-width h around f on [a, b], filled.
#let band(f, a, b, h, n: 80) = {
  import cetz.draw: *
  let left = samples(t => offset(f, t, h), a, b, n: n)
  let right = samples(t => offset(f, t, -h), a, b, n: n)
  line(..left, ..right.rev(), close: true, fill: track-fill, stroke: none)
  line(..left, stroke: border + 0.8pt)
  line(..right, stroke: border + 0.8pt)
}
