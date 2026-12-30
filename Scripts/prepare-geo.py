"""Keep geographic detail to 0.001° and strip metadata unrelated to drawing."""
import hashlib
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parents[1]
src = pathlib.Path(sys.argv[1]) if len(sys.argv)>1 else root / 'work'
dest = root / 'Meridian/Resources/Geo'
dest.mkdir(parents=True, exist_ok=True)
def reduce_geometry(coords):
    if isinstance(coords[0], (float, int)):
        return [round(c, 3) for c in coords[:2]]
    return [reduce_geometry(row) for row in coords]

for name, expected in [
    ('ne_50m_land.geojson','e874b27a51d146452be360cafb3cc50c86001074a67d534113e6534682f9826b'),
    ('ne_50m_admin_0_boundary_lines_land.geojson','2faac4f6b34386f3d21b6e018cf151f241f00e5c936d44dd17d7d9bfb147fa48')
]:
    data = (src/name).read_bytes()
    if hashlib.sha256(data).hexdigest()!=expected:
        raise ValueError('Unexpected Natural Earth file ' + name)
    features = []
    for feature in json.loads(data)['features']:
        g = feature['geometry']
        features.append({'type':'Feature','properties':{},'geometry':{'type':g['type'],'coordinates':reduce_geometry(g['coordinates'])}})
    (dest/name).write_text(json.dumps({'type':'FeatureCollection','features':features}, separators=(',',':')))
    print(name, len(features))
