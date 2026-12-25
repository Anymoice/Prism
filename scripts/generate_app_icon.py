#!/usr/bin/env python3
"""
Generates the monochrome Black & White Prism macOS 26 AppIcon asset catalog
supporting both Light (Any) and Dark appearances with 4x supersampled anti-aliasing.
"""

import json
import math
import os
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS_DIR = os.path.join(ROOT, "Prism", "Resources", "Assets.xcassets")
APPICON_DIR = os.path.join(ASSETS_DIR, "AppIcon.appiconset")
os.makedirs(APPICON_DIR, exist_ok=True)


def render_prism_icon(dark: bool, size: int = 1024) -> Image.Image:
    # 4x supersampling for razor-sharp geometric edges
    S = size * 4
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # 1. Background vertical subtle monochrome gradient
    bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    bg_draw = ImageDraw.Draw(bg)
    top_col = (26, 26, 30) if dark else (252, 252, 254)
    bot_col = (9, 9, 11) if dark else (232, 232, 237)
    for y in range(S):
        t = y / (S - 1)
        r = int(top_col[0] + (bot_col[0] - top_col[0]) * t)
        g = int(top_col[1] + (bot_col[1] - top_col[1]) * t)
        b = int(top_col[2] + (bot_col[2] - top_col[2]) * t)
        bg_draw.line([(0, y), (S, y)], fill=(r, g, b, 255))

    # macOS squircle-like rounded rect inset (Apple HIG 10% margin on 1024 canvas -> 824px body)
    margin = int(S * 0.095)
    radius = int(S * 0.215)
    mask = Image.new("L", (S, S), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.rounded_rectangle(
        [margin, margin, S - margin, S - margin],
        radius=radius,
        fill=255,
    )
    img.paste(bg, (0, 0), mask)

    # Subtle inner edge sheen (inset cleanly without double-border gap)
    draw = ImageDraw.Draw(img, "RGBA")
    rim_color = (255, 255, 255, 28) if dark else (0, 0, 0, 22)
    draw.rounded_rectangle(
        [margin + 2, margin + 2, S - margin - 2, S - margin - 2],
        radius=radius - 2,
        outline=rim_color,
        width=int(S * 0.003),
    )

    # 2. Geometric Optical Prism Geometry
    cx = S * 0.50
    top_y = S * 0.235
    bot_y = S * 0.755
    half_base = S * 0.295

    apex = (cx, top_y)
    left_pt = (cx - half_base, bot_y)
    right_pt = (cx + half_base, bot_y)
    ridge_bot = (cx - S * 0.018, bot_y)

    # 3. Incoming monochromatic beam (left) & 3 refracted diverging beams (right)
    beam_color = (255, 255, 255, 235) if dark else (18, 18, 22, 225)
    beam_mid = (220, 220, 228, 175) if dark else (68, 68, 76, 175)
    beam_soft = (175, 175, 185, 120) if dark else (118, 118, 128, 120)

    in_start = (margin + S * 0.06, S * 0.565)
    in_hit = (cx - half_base * 0.46, S * 0.495)
    draw.line([in_start, in_hit], fill=beam_color, width=int(S * 0.017))

    out_hit_1 = (cx + half_base * 0.40, S * 0.475)
    out_hit_2 = (cx + half_base * 0.45, S * 0.505)
    out_hit_3 = (cx + half_base * 0.50, S * 0.535)

    right_edge_x = S - margin - S * 0.06
    draw.line([out_hit_1, (right_edge_x, S * 0.455)], fill=beam_color, width=int(S * 0.014))
    draw.line([out_hit_2, (right_edge_x, S * 0.525)], fill=beam_mid, width=int(S * 0.014))
    draw.line([out_hit_3, (right_edge_x, S * 0.595)], fill=beam_soft, width=int(S * 0.014))

    # 4. Soft drop shadow beneath the prism triangle
    shadow_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    s_draw = ImageDraw.Draw(shadow_layer, "RGBA")
    shadow_offset = int(S * 0.016)
    s_col = (0, 0, 0, 145) if dark else (0, 0, 0, 44)
    s_draw.polygon(
        [
            (apex[0], apex[1] + shadow_offset),
            (left_pt[0], left_pt[1] + shadow_offset),
            (right_pt[0], right_pt[1] + shadow_offset),
        ],
        fill=s_col,
    )
    shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(radius=int(S * 0.022)))
    img = Image.alpha_composite(img, shadow_layer)
    draw = ImageDraw.Draw(img, "RGBA")

    # 5. Sculptural Two-Facet Monochrome Glass Prism (clean polygon fill, no broken apex stroke)
    left_facet_fill = (250, 250, 252, 255) if dark else (14, 14, 18, 255)
    right_facet_fill = (182, 182, 192, 255) if dark else (58, 58, 66, 255)
    inner_refract_fill = (255, 255, 255, 76) if dark else (255, 255, 255, 230)

    draw.polygon([apex, left_pt, ridge_bot], fill=left_facet_fill)
    draw.polygon([apex, ridge_bot, right_pt], fill=right_facet_fill)

    # Internal diagonal refraction band inside the prism
    draw.polygon(
        [in_hit, out_hit_1, out_hit_3, (in_hit[0] + S * 0.020, in_hit[1] + S * 0.028)],
        fill=inner_refract_fill,
    )

    # Subtle central crystal ridge line
    ridge_col = (130, 130, 142, 140) if dark else (255, 255, 255, 65)
    draw.line([apex, ridge_bot], fill=ridge_col, width=int(S * 0.004))

    return img.resize((size, size), Image.Resampling.LANCZOS)


def main():
    light_master = render_prism_icon(dark=False, size=1024)
    dark_master = render_prism_icon(dark=True, size=1024)

    # Save root Assets.xcassets Contents.json
    with open(os.path.join(ASSETS_DIR, "Contents.json"), "w") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)

    sizes = [
        ("16x16", "1x", 16),
        ("16x16", "2x", 32),
        ("32x32", "1x", 32),
        ("32x32", "2x", 64),
        ("128x128", "1x", 128),
        ("128x128", "2x", 256),
        ("256x256", "1x", 256),
        ("256x256", "2x", 512),
        ("512x512", "1x", 512),
        ("512x512", "2x", 1024),
    ]

    images_json = []
    for size_label, scale_label, px in sizes:
        light_name = f"icon_light_{px}x{px}_{scale_label}.png"
        dark_name = f"icon_dark_{px}x{px}_{scale_label}.png"

        light_master.resize((px, px), Image.Resampling.LANCZOS).save(os.path.join(APPICON_DIR, light_name))
        dark_master.resize((px, px), Image.Resampling.LANCZOS).save(os.path.join(APPICON_DIR, dark_name))

        images_json.append({
            "filename": light_name,
            "idiom": "mac",
            "scale": scale_label,
            "size": size_label,
        })
        images_json.append({
            "appearances": [{"appearance": "luminosity", "value": "dark"}],
            "filename": dark_name,
            "idiom": "mac",
            "scale": scale_label,
            "size": size_label,
        })

    contents = {
        "images": images_json,
        "info": {"author": "xcode", "version": 1},
    }
    with open(os.path.join(APPICON_DIR, "Contents.json"), "w") as f:
        json.dump(contents, f, indent=2)

    print(f"Generated {len(images_json)} Light/Dark monochrome icons in {APPICON_DIR}")


if __name__ == "__main__":
    main()
