# MuseMouse cursor

[日本語](README.ja.md) · [Contributing](../CONTRIBUTING.md)

[Pointer.usda](Pointer.usda) is the editable OpenUSD source. It contains one closed
mesh, its pose and a porcelain material. The 246 control points and 244 quads form
a smooth surface with Catmull-Clark subdivision. [render.py](render.py) sets up
the camera, lighting and indigo background. The app only ships the rendered PNGs.

## Render and export

Use Blender 5.2 and ImageMagick 7 (`magick` on PATH). Run these commands at the
repository root. Ordinary builds and CI use the checked-in images.

```sh
make icon
make check
```

The Makefile finds Blender in the standard macOS application folder or on PATH.
Use `make icon BLENDER=/path/to/blender` for another location. You can also
import the USD source directly in Blender with **Import Subdivision Scheme** enabled.

The command replaces [AppIcon.png](../Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png)
(1024 × 1024) and [LinkMark.png](../Resources/Assets.xcassets/LinkMark.imageset/LinkMark.png)
(256 × 256, used in the app and both READMEs). It also creates these local files in
`build/icon/`, which Git ignores.

| File | Use |
| --- | --- |
| `Pointer.blend` | Edit the mesh, modifier, camera and lights. Press F12 to render. |
| `Pointer.usdz` | Preview the standalone model in Quick Look. |
| `Pointer.glb` | Import the standalone model into a web or 3D project. |
| `Render.png` | Inspect the 2048 × 2048 render before downsampling. |

## Change the design

Save a copy of the Blender scene before editing. Running `make icon` replaces the
generated files. For a new pose or finish, edit `xformOp:rotateXYZ` or the
`Porcelain` material in the USD source. For a shape change in Blender, keep the
subdivision modifier live, select just the cursor and export it as text USD
(`.usda`) with **Selection Only**, **Best Match** subdivision and **USD Preview
Surface Network**. Keep the model self-contained. Replace `Pointer.usda` and rerun the
commands above. Change the lighting and framing in `render.py`.

Review both PNGs at icon size and commit them with any source changes.
