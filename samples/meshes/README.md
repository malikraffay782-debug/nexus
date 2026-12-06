# Sample meshes (`assets/meshes/{id}.json`)

Copy into a project as `assets/meshes/<id>.json`, then set a node’s **mesh** field to `<id>` (custom token, not a built-in like `crate`).

## Format

```json
{
  "version": 1,
  "edges": [ { "a": [x, y], "b": [x, y] } ],
  "vertices": [ x,y,z, x,y,z, ... ],
  "indices": [ i0, i1, i2, ... ]
}
```

| Field | Required | Use |
|-------|----------|-----|
| `edges` | one of edges **or** solid | CPU / editor wireframe |
| `vertices` + `indices` | one of edges **or** solid | GLES solid (triangle list) |

- Unit space roughly **[-1, 1]**; coords capped at **±2**.
- Hard caps (2 GB phones): ≤64 edges, ≤512 verts, ≤2048 indices, ≤16 KB file.
- GLES prefers the solid when both are present; otherwise expands edges to thin quads.

## Samples

| File | Solid | Notes |
|------|-------|-------|
| `wedge.json` | yes | Outer + inner wedge, slight Z thickness |
| `pyramid.json` | yes | Square base + apex toward −Z |
