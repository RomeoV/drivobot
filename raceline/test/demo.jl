# The demo track from the problem statement: an 11-point polyline, K = 4, w = 8 m.
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
demo_points() = V2[(0, 0), (60, -10), (120, 0), (150, 40), (130, 90), (80, 80), (50, 110), (10, 130), (-40, 110), (-50, 60), (-30, 20)]
demo_track() = Track(demo_points(), 8.0; K = 4)
