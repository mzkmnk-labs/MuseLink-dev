"""Run with `make icon` to rebuild the two iOS assets and local 3D exports."""

import math
from pathlib import Path
import shutil
import subprocess

import bpy
from mathutils import Matrix


ART = Path(__file__).resolve().parent
OUTPUT = ART.parent / "build" / "icon"
ASSETS = ART.parent / "Resources" / "Assets.xcassets"


def load_pointer(scene):
    bpy.ops.wm.usd_import(filepath=str(ART / "Pointer.usda"), import_subdivision=True)
    pointer, = (obj for obj in scene.objects if obj.type == "MESH")
    smooth, = (modifier for modifier in pointer.modifiers if modifier.type == "SUBSURF")
    if not pointer.active_material or pointer.data.validate():
        raise ValueError("Expected a valid subdivision mesh with a material")
    smooth.levels = 3
    smooth.render_levels = 3
    return pointer, smooth


def export_model(pointer):
    # Bake the rounded surface for viewers without Catmull-Clark support.
    bpy.ops.object.select_all(action="DESELECT")
    pointer.select_set(True)
    bpy.context.view_layer.objects.active = pointer
    bpy.ops.export_scene.gltf(
        filepath=str(OUTPUT / "Pointer.glb"), use_selection=True, export_apply=True,
    )
    bpy.ops.wm.usd_export(
        filepath=str(OUTPUT / "Pointer.usdz"), selected_objects_only=True,
        export_subdivision="TESSELLATE", convert_orientation=True,
        export_custom_properties=False, convert_world_material=False,
    )


def backdrop(scene):
    # Keep the dark indigo gradient visible to the camera only. The porcelain
    # reflects a softer studio environment, independent of the background.
    scene.world = bpy.data.worlds.new("Indigo")
    tree = scene.world.node_tree
    coords = tree.nodes.new("ShaderNodeTexCoord")
    distance = tree.nodes.new("ShaderNodeVectorMath")
    distance.operation = "DISTANCE"
    distance.inputs[1].default_value = (0.982, 0.025, 0)
    gradient = tree.nodes.new("ShaderNodeValToRGB")
    gradient.color_ramp.interpolation = "EASE"
    gradient.color_ramp.elements[0].color = (0.0023, 0.0014, 0.164, 1)
    gradient.color_ramp.elements[1].color = (0.00086, 0.00065, 0.016, 1)
    path = tree.nodes.new("ShaderNodeLightPath")
    mix = tree.nodes.new("ShaderNodeMixRGB")
    mix.inputs[1].default_value = (0.135, 0.13, 0.25, 1)
    tree.links.new(coords.outputs["Window"], distance.inputs[0])
    tree.links.new(distance.outputs["Value"], gradient.inputs["Fac"])
    tree.links.new(gradient.outputs["Color"], mix.inputs[2])
    tree.links.new(path.outputs["Is Camera Ray"], mix.inputs[0])
    tree.links.new(mix.outputs[0], tree.nodes["Background"].inputs["Color"])
    coords.location, distance.location = (-1200, 0), (-990, 0)
    gradient.location, path.location, mix.location = (-780, 0), (-780, 450), (-420, 160)


def studio(scene):
    def place(data, location):
        obj = bpy.data.objects.new(data.name, data)
        scene.collection.objects.link(obj)
        obj.location = location
        return obj

    def softbox(name, position, power, color, width, height=None, roll=0):
        light = bpy.data.lights.new(name, "AREA")
        light.energy = power
        light.color = color
        light.shape = "RECTANGLE" if height else "DISK"
        light.size = width
        if height:
            light.size_y = height
        obj = place(light, position)
        aim = (-obj.location).to_track_quat("-Z", "Y").to_matrix()
        obj.rotation_euler = (aim @ Matrix.Rotation(math.radians(roll), 3, "Z")).to_euler()

    scene.camera = place(bpy.data.cameras.new("Icon"), (0, -3, 0))
    scene.camera.rotation_euler.x = math.pi / 2
    scene.camera.data.type = "ORTHO"
    scene.camera.data.ortho_scale = 1.075
    softbox("Key", (-2.25, -0.47, 1.64), 33, (1, 0.935, 0.865), 0.62, 1.42, -18)
    softbox("Fill", (0.08, -2.06, 0.64), 41, (1, 0.965, 0.935), 2.4)
    softbox("Silver edge", (-1.28, 0.72, 0.02), 17, (0.85, 0.89, 1), 0.36, 2)
    softbox("Indigo bounce", (0.6, 1.1, -1.28), 24, (0.09, 0.102, 1), 2.3, 1.9)
    softbox("Underfill", (0.25, -0.01, -1.9), 9, (0.21, 0.226, 1), 1.55, 2)
    softbox("Rim", (1.07, 0.34, 0.85), 20, (0.64, 0.65, 1), 0.46, 1.5)
    backdrop(scene)
    # Open the editable file framed on the cursor, with the studio out of the way.
    for area in bpy.context.screen.areas:
        if area.type == "VIEW_3D":
            viewport = area.spaces.active
            viewport.camera = scene.camera
            viewport.region_3d.view_perspective = "CAMERA"
            viewport.region_3d.view_distance = 1.9
            viewport.overlay.show_extras = False


def render(scene):
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 48
    scene.cycles.use_adaptive_sampling = False
    scene.cycles.use_denoising = True
    scene.cycles.max_bounces = 4
    scene.cycles.seed = 42
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.exposure = -0.05
    scene.render.resolution_x = scene.render.resolution_y = 2048
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGB"
    scene.render.image_settings.color_depth = "16"
    scene.render.filepath = "//Render.png"
    bpy.ops.wm.save_as_mainfile(filepath=str(OUTPUT / "Pointer.blend"), relative_remap=False)
    bpy.ops.render.render(write_still=True)


def publish(size, destination):
    # Downsample in linear light and exclude Blender's local file and render metadata.
    subprocess.run([
        "magick", str(OUTPUT / "Render.png"), "-colorspace", "RGB", "-filter", "Lanczos",
        "-resize", f"{size}x{size}", "-colorspace", "sRGB", "-strip", "-depth", "8",
        "-define", "png:exclude-chunk=all", f"PNG24:{destination}",
    ], check=True)


if __name__ == "__main__":
    if not bpy.app.background or not shutil.which("magick"):
        raise SystemExit("Run make icon with Blender and ImageMagick 7 installed")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    pointer, subdivision = load_pointer(scene)
    export_model(pointer)
    subdivision.render_levels = 4
    studio(scene)
    render(scene)
    publish(1024, ASSETS / "AppIcon.appiconset" / "AppIcon.png")
    publish(256, ASSETS / "LinkMark.imageset" / "LinkMark.png")
