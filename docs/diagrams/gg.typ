// The car's acceleration limits, in the frame of its velocity: the friction circle cut by drive and brake.
#import "style.typ": *
#show: setup
#cetz.canvas(length: 1.3cm, {
  import cetz.draw: *
  let (r, d, b) = (2.0, 0.95, 1.55)   // μg, a_drive, a_brake (to scale: 9.81, 4, 8 is 2, 0.82, 1.63)
  let pts = range(181).map(i => { let φ = 2 * calc.pi * i / 180; (calc.max(-b, calc.min(d, r * calc.cos(φ))), r * calc.sin(φ)) })
  line(..pts, close: true, fill: ok-col.lighten(80%), stroke: ok-col + 1pt)
  circle((0, 0), radius: r, stroke: (paint: luma(140), dash: "dashed", thickness: 0.7pt))
  line((-2.6, 0), (2.7, 0), stroke: 0.6pt, mark: arrow)
  line((0, -2.5), (0, 2.6), stroke: 0.6pt, mark: arrow)
  content((2.75, 0), [$a dot hat(v)$], anchor: "west")
  content((0.1, 2.6), [$a dot hat(v)^perp$], anchor: "west")
  line((d, -2.4), (d, 2.4), stroke: (paint: vec-col, dash: "dotted"))
  line((-b, -2.4), (-b, 2.4), stroke: (paint: vec-col, dash: "dotted"))
  content((d + 0.05, -2.3), text(fill: vec-col)[$a_"drive"$], anchor: "south-west")
  content((-b - 0.05, -2.3), text(fill: vec-col)[$-a_"brake"$], anchor: "south-east")
  line((0, 0), (calc.cos(2.2) * r, calc.sin(2.2) * r), stroke: (paint: luma(140), thickness: 0.7pt), mark: arrow)
  content((calc.cos(2.2) * r * 0.55 - 0.1, calc.sin(2.2) * r * 0.55), text(fill: luma(100))[$mu g$], anchor: "south-east")
  content((3.5, 1.2), align(left, text(size: 9pt)[grip: $norm(a) <= mu g$ \ drive, brake: \ $-a_"brake" <= a dot hat(v) <= a_"drive"$]), anchor: "west")
  content((3.5, -1.0), align(left, text(size: 9pt)[the frame turns with $hat(v)$: \ fixed $v$, a convex set of $a$; \ jointly, not]), anchor: "west")
})
