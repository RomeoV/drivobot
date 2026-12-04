// Two feasible lines and their average: in the plane, the average leaves the track; in (θ, n), it doesn't.
#import "style.typ": *
#show: setup
#cetz.canvas(length: 1.1cm, {
  import cetz.draw: *
  // (a) the track, a band around a closed curve: not a convex set
  let f = t => (2.4 * calc.cos(t), 1.6 * calc.sin(t))
  let h = 0.45
  let outer = samples(t => offset(f, t, -h), 0, 2 * calc.pi, n: 120)
  let inner = samples(t => offset(f, t, h), 0, 2 * calc.pi, n: 120)
  line(..outer, close: true, fill: track-fill, stroke: border + 0.8pt)
  line(..inner, close: true, fill: white, stroke: border + 0.8pt)
  let (p, q) = (f(2.6), f(-0.5))
  let m = ((p.at(0) + q.at(0)) / 2, (p.at(1) + q.at(1)) / 2)
  line(p, q, stroke: (paint: bad-col, dash: "dashed", thickness: 0.8pt))
  for (x, l, an) in ((p, $p$, "south-east"), (q, $p'$, "north-west")) {
    circle(x, radius: 0.08, fill: line-col, stroke: none); content(add(x, (0.05, 0.05)), l, anchor: an)
  }
  content(m, text(fill: bad-col, size: 13pt)[$times$])
  content(add(m, (0, -0.2)), align(center, text(fill: bad-col, size: 9pt)[$(p + p')\/2$: \ off the track]), anchor: "north")
  content((0, -2.5), [(a) positions $p in RR^2$], anchor: "north")
  // (b) the same two points in (θ, n): a box
  let (x0, y0, W, H) = (4.2, -0.9, 4.0, 1.8)
  rect((x0, y0), (x0 + W, y0 + H), fill: track-fill, stroke: border + 0.8pt)
  let g = (θ, n) => (x0 + W * θ, y0 + H * (n + 0.5))
  let (tp, tq) = (2.6 / (2 * calc.pi), 1 - 0.5 / (2 * calc.pi))
  let (P, Q) = (g(tp, 0.15), g(tq, -0.2))
  line(P, Q, stroke: (paint: ok-col, dash: "dashed", thickness: 0.8pt))
  circle(P, radius: 0.08, fill: line-col, stroke: none); circle(Q, radius: 0.08, fill: line-col, stroke: none)
  content(add(P, (0, 0.12)), $(theta, n)$, anchor: "south")
  content(add(Q, (0, -0.12)), $(theta', n')$, anchor: "north")
  content((x0, y0 - 0.1), $0$, anchor: "north"); content((x0 + W, y0 - 0.1), $1$, anchor: "north")
  content((x0 + W / 2, y0 - 0.1), $theta$, anchor: "north")
  content((x0 - 0.1, y0 + H), $w\/2$, anchor: "east"); content((x0 - 0.1, y0), $-w\/2$, anchor: "east")
  content((x0 + W / 2, -2.5), [(b) track coordinates: a box; \ but $p(theta, n)$ is nonlinear], anchor: "north")
})
