// The track's coordinates: centerline c(θ), tangent, unit normal, offset n, width w.
#import "style.typ": *
#show: setup
#cetz.canvas(length: 1.25cm, {
  import cetz.draw: *
  let f = t => (t, 1.1 * calc.sin(t / 1.6))
  let h = 1.0
  band(f, -0.3, 8.3, h)
  line(..samples(f, -0.3, 8.3), stroke: (paint: centre, dash: "dashed", thickness: 0.8pt))
  content(add(f(7.6), (0.1, 0.25)), text(fill: centre)[$c(theta)$], anchor: "south-west")
  // ticks of θ along the centerline
  for t in (0.5, 1.5, 2.5) {
    let a = offset(f, t, 0.1); let b = offset(f, t, -0.1)
    line(a, b, stroke: centre + 0.8pt)
  }
  line(..samples(t => offset(f, t, -0.3), 0.4, 2.7, n: 20), stroke: centre + 0.6pt, mark: arrow)
  content(offset(f, 1.5, -0.4), text(fill: centre, size: 9pt)[$theta$ increasing], anchor: "north")
  // one sample
  let t = 4.2
  let c = f(t)
  let tg = unit-tangent(f, t)
  let nn = unit-normal(f, t)
  let p = offset(f, t, 0.78)
  circle(c, radius: 0.06, fill: black, stroke: none)
  content(add(c, (0.0, -0.18)), $c(theta_k)$, anchor: "north-east")
  line(c, add(c, tg, s: 1.5), stroke: vec-col + 1pt, mark: arrow)
  content(add(c, tg, s: 1.55), text(fill: vec-col)[$c'(theta_k)$], anchor: "west")
  line(c, add(c, nn, s: 0.45), stroke: (paint: vec-col, thickness: 1pt), mark: arrow)
  content(add(add(c, nn, s: 0.3), tg, s: 0.12), text(fill: vec-col)[$hat(N)(theta_k)$], anchor: "west")
  circle(p, radius: 0.08, fill: line-col, stroke: none)
  content(add(p, (0.0, 0.14)), box(fill: white.transparentize(25%), inset: 2pt, text(fill: line-col)[$p_k = c(theta_k) + n_k hat(N)(theta_k)$]), anchor: "south")
  line(add(c, tg, s: -0.25), add(p, tg, s: -0.25), stroke: 0.6pt, mark: (start: "|", end: "|", scale: 0.6))
  content(add(add(c, nn, s: 0.4), tg, s: -0.32), $n_k$, anchor: "east")
  // width
  let u = 6.4
  line(offset(f, u, -h), offset(f, u, h), stroke: 0.6pt, mark: (start: "stealth", end: "stealth", fill: black, scale: 0.7))
  content(add(offset(f, u, 0.1), unit-tangent(f, u), s: 0.12), $w$, anchor: "west")
})
