"""Render transparent product frames from an isolated, tracked Blender scene."""
import argparse
from pathlib import Path
import sys
import bpy

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--frames", required=True, help="10,31,72 or 10-72 inclusive")
    parser.add_argument("--samples", type=int, default=64)
    args = parser.parse_args(sys.argv[sys.argv.index("--")+1:])
    scene = bpy.context.scene
    if not scene.camera or args.samples < 1:
        raise ValueError("Set a scene camera and positive sample count")
    frames = set()
    for item in args.frames.split(","):
        a, sep, b = item.partition("-")
        lo, hi = int(a), int(b if sep else a)
        if not scene.frame_start <= lo <= hi <= scene.frame_end:
            raise ValueError("Frame range outside scene or reversed")
        frames.update(range(lo, hi+1))
    folder = args.out.resolve()
    folder.mkdir(exist_ok=True, parents=True)
    targets = {i:folder/f"product_{i:06d}.png" for i in sorted(frames)}
    if any(path.exists() for path in targets.values()):
        raise FileExistsError("Use a fresh output folder to avoid overwriting frames")
    r = scene.render
    r.engine = "CYCLES"
    scene.cycles.samples = args.samples
    r.film_transparent = True
    r.use_compositing = r.use_sequencer = False
    r.resolution_percentage = 100
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA"
    r.image_settings.color_depth = "16"
    for i,path in targets.items():
        scene.frame_set(i)
        r.filepath = str(path)
        if "FINISHED" not in bpy.ops.render.render(write_still=True) or not path.is_file():
            raise RuntimeError(f"Render failed at {i}")
    print("PRODUCT_RENDER_OK",len(targets))

if __name__ == "__main__":
    main()
