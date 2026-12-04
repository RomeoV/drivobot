// The line, sampled uniformly in time: dense where the car is slow. Central differences give v and a.
#import "style.typ": *
#show: setup
#cetz.canvas(length: 1.2cm, {
  import cetz.draw: *
  // a hairpin: a line through it, and samples at progress t_k = t(τ_k) with the car slow at the apex
  let f = t => (3.2 * calc.sin(t), 2.2 * calc.cos(t) - 0.0 * t)
  let h = 0.75
  band(t => (3.6 * calc.sin(t), 2.6 * calc.cos(t)), -2.2, 2.2, 0.85)
  let speed = t => 0.25 + 0.75 * calc.pow(calc.abs(t) / 2.2, 1.5)   // slowest at the apex t = 0
  // integrate dt/dτ ∝ speed: samples uniform in τ
  let ts = (-2.1,)
  while ts.last() < 2.1 { ts.push(ts.last() + 0.3 * speed(ts.last())) }
  line(..samples(f, -2.2, 2.2), stroke: line-col.lighten(40%) + 1pt)
  ts = ts.filter(t => t <= 2.2)
  for t in ts { circle(f(t), radius: 0.055, fill: line-col, stroke: none) }
  // the stencil at one sample
  let k = ts.position(t => t > 1.0)
  let (pm, p0, pp) = (f(ts.at(k - 1)), f(ts.at(k)), f(ts.at(k + 1)))
  let v = ((pp.at(0) - pm.at(0)) / 2, (pp.at(1) - pm.at(1)) / 2)
  let a = (pp.at(0) - 2 * p0.at(0) + pm.at(0), pp.at(1) - 2 * p0.at(1) + pm.at(1))
  for (q, l) in ((pm, $p_(k-1)$), (p0, $p_k$), (pp, $p_(k+1)$)) {
    circle(q, radius: 0.08, fill: black, stroke: none)
    content((q.at(0) * 1.13, q.at(1) * 1.13), l)
  }
  line(p0, add(p0, v, s: 3), stroke: vec-col + 1pt, mark: arrow)
  content(add(p0, v, s: 3.1), text(fill: vec-col)[$D_1 p_k$], anchor: "north-west")
  line(p0, add(p0, a, s: 9), stroke: vec-col + 1pt, mark: arrow)
  content(add(p0, a, s: 9.3), text(fill: vec-col)[$D_2 p_k$], anchor: "north-east")
  content((4.3, 2.0), align(left, text(size: 9pt)[samples $tau_k = (k-1)\/N$: \ uniform in time, so \ dense where slow]), anchor: "west")
  content((4.3, -1.2), align(left, text(size: 9pt)[$D_1 p_k = N (p_(k+1) - p_(k-1)) \/ 2$ \ $D_2 p_k = N^2 (p_(k+1) - 2 p_k + p_(k-1))$]), anchor: "west")
})
