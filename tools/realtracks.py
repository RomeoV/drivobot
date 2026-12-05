"""
Real tracks for the /tracks/ demo, one JSON per track in web/tracks/data/:

- the track, from the TUM racetrack database (github.com/TUMFTM/racetrack-database, LGPL-3.0): its
  centerline moved to the middle of the track and the track's widths, in metres;
- TUM's minimum-curvature race line, for comparison;
- the weather in the session (OpenF1): air and track temperature, pressure, rain, and the air's density;
- Max Verstappen's three fastest laps of the 2025 qualifying there, from OpenF1 (api.openf1.org):
  car positions (≈ 4 Hz) and speeds, moved onto the TUM track by a rigid fit (rotation and
  translation: ICP), since the two are surveyed in different frames.

usage: python3 tools/realtracks.py <racetrack-database checkout> [out dir]
"""
import json, sys, time, urllib.request
from datetime import datetime, timedelta
from pathlib import Path
import numpy as np
from scipy.spatial import cKDTree

YEAR, DRIVER, LAPS = 2025, "VER", 3
MAXFIT = 10.0   # m: the 99th percentile of the laps' distances to the track's middle, fitted; past it, skipped
# OpenF1's circuit_short_name → the TUM database's track
TRACKS = {"Monza": "Monza", "Spa-Francorchamps": "Spa", "Silverstone": "Silverstone", "Hungaroring": "Budapest",
          "Suzuka": "Suzuka", "Spielberg": "Spielberg", "Zandvoort": "Zandvoort", "Catalunya": "Catalunya",
          "Montreal": "Montreal", "Austin": "Austin", "Mexico City": "MexicoCity", "Interlagos": "SaoPaulo",
          "Melbourne": "Melbourne", "Shanghai": "Shanghai", "Sakhir": "Sakhir", "Yas Marina Circuit": "YasMarina"}


def get(query):
    for attempt in range(5):
        try:
            with urllib.request.urlopen("https://api.openf1.org/v1/" + query, timeout=60) as r:
                return json.load(r)
        except Exception:
            if attempt == 4:
                raise
            time.sleep(2 ** attempt)


def tum(db, name):
    """The track's middle line and widths (m), and TUM's race line."""
    r = np.loadtxt(db / "tracks" / f"{name}.csv", delimiter=",", comments="#")
    c, wr, wl = r[:, :2], r[:, 2], r[:, 3]
    t = np.roll(c, -1, 0) - np.roll(c, 1, 0)
    t /= np.linalg.norm(t, axis=1)[:, None]
    mid = c + ((wl - wr) / 2)[:, None] * np.stack([-t[:, 1], t[:, 0]], 1)   # left normal
    race = np.loadtxt(db / "racelines" / f"{name}.csv", delimiter=",", comments="#")
    return mid, wl + wr, race


def densify(poly, step=1.0):
    """The closed polyline as points `step` apart (or closer)."""
    out = []
    for a, b in zip(poly, np.roll(poly, -1, 0)):
        n = max(1, int(np.ceil(np.linalg.norm(b - a) / step)))
        out.append(a + (b - a) * (np.arange(n) / n)[:, None])
    return np.concatenate(out)


def rigid(P, Q):
    """The rotation R and translation t minimizing Σ‖R pᵢ + t − qᵢ‖² (Kabsch, no reflection)."""
    mp, mq = P.mean(0), Q.mean(0)
    U, _, Vt = np.linalg.svd((P - mp).T @ (Q - mq))
    D = np.diag([1, np.sign(np.linalg.det(Vt.T @ U.T))])
    R = Vt.T @ D @ U.T
    return R, mq - R @ mp


def icp(P, target):
    """The rigid map of the points P onto the curve `target` (dense points): best of 72 starting angles."""
    tree, best = cKDTree(target), None
    for φ in np.radians(np.arange(0, 360, 5)):
        R = np.array([[np.cos(φ), -np.sin(φ)], [np.sin(φ), np.cos(φ)]])
        t = target.mean(0) - R @ P.mean(0)
        for _ in range(60):
            _, i = tree.query(P @ R.T + t)
            R, t = rigid(P, target[i])
        d, _ = tree.query(P @ R.T + t)
        rms = float(np.sqrt(np.mean(d ** 2)))
        if best is None or rms < best[0]:
            best = (rms, R, t, float(np.percentile(d, 99)))
    return best


def laps(session):
    """The driver's fastest laps of the session: time, positions (m, OpenF1's frame), speeds (km/h)."""
    d = next(x for x in get(f"drivers?session_key={session}") if x["name_acronym"] == DRIVER)
    n = d["driver_number"]
    fast = sorted((l for l in get(f"laps?session_key={session}&driver_number={n}") if l["lap_duration"]),
                  key=lambda l: l["lap_duration"])[:LAPS]
    out = []
    for l in fast:
        t0 = datetime.fromisoformat(l["date_start"])
        t1 = t0 + timedelta(seconds=l["lap_duration"])
        w = f"session_key={session}&driver_number={n}&date>={t0.isoformat()}&date<={t1.isoformat()}"
        loc, car = get("location?" + w), get("car_data?" + w)
        ts = lambda xs: np.array([(datetime.fromisoformat(x["date"]) - t0).total_seconds() for x in xs])
        t = ts(loc)
        out.append(dict(lap=l["lap_number"], time=l["lap_duration"], t=t,
                        xy=np.array([[x["x"], x["y"]] for x in loc]) / 10,   # OpenF1: decimetres
                        speed=np.interp(t, ts(car), [x["speed"] for x in car])))
    return d["full_name"], out


def weather(session):
    """The session's weather, its means: air and track temperature (°C), pressure (hPa), any rain, air density (kg/m³)."""
    w = get(f"weather?session_key={session}")
    mean = lambda k: float(np.mean([x[k] for x in w]))
    air, p = mean("air_temperature"), mean("pressure")
    return dict(air=round(air, 1), track=round(mean("track_temperature"), 1), pressure=round(p, 1),
                rain=any(x["rainfall"] for x in w), rho=round(100 * p / (287.05 * (air + 273.15)), 3))   # dry air


def main(db, out):
    out.mkdir(parents=True, exist_ok=True)
    sessions = get(f"sessions?year={YEAR}&session_name=Qualifying")
    index = []
    for s in sessions:
        name = TRACKS.get(s["circuit_short_name"])
        if name is None:
            continue
        mid, width, race = tum(db, name)
        driver, ls = laps(s["session_key"])
        rms, R, t, p99 = icp(np.concatenate([l["xy"] for l in ls]), densify(mid))
        print(f"{name:12} {s['circuit_short_name']:20} laps {[l['time'] for l in ls]}  fit rms {rms:.1f} m, p99 {p99:.1f} m")
        if p99 > MAXFIT:
            print("  skipped: the laps do not fit the track (rebuilt since it was surveyed?)")
            continue
        r1 = lambda a: np.round(a, 1).tolist()
        json.dump(dict(
            name=name, circuit=s["circuit_short_name"], country=s["country_name"],
            source="TUM racetrack database (LGPL-3.0); laps: OpenF1",
            centerline=r1(mid), width=r1(width), raceline=r1(race),
            fit=dict(rms=round(rms, 2), p99=round(p99, 2)), weather=weather(s["session_key"]),
            laps=[dict(driver=driver, session=f"{YEAR} {s['country_name']} qualifying", lap=l["lap"], time=l["time"],
                       t=np.round(l["t"], 3).tolist(), xy=r1(l["xy"] @ R.T + t), speed=np.round(l["speed"]).tolist())
                  for l in ls]),
            open(out / f"{name}.json", "w"), separators=(",", ":"))
        index.append(dict(name=name, circuit=s["circuit_short_name"], best=min(l["time"] for l in ls), fit=round(rms, 2)))
    json.dump(index, open(out / "index.json", "w"), indent=1)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2] if len(sys.argv) > 2 else "web/tracks/data"))
