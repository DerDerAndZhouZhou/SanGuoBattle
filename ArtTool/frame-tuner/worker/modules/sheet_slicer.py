from __future__ import annotations

import argparse
import json
import math
import re
import shutil
import sys
from collections import deque
from pathlib import Path

from PIL import Image, ImageDraw

try:
    from worker.modules import chroma_key
except ModuleNotFoundError:
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from worker.modules import chroma_key


BASE_CANVAS = (256, 384)
ALPHA_THRESHOLD = 8
MARGIN_RATIO = 0.03


def parse_canvas(value: str) -> tuple[int, int]:
    match = re.fullmatch(r"(\d+)x(\d+)", value.strip().lower())
    if not match:
        raise argparse.ArgumentTypeError("canvas must use WxH, for example 64x64")
    width, height = (int(match.group(1)), int(match.group(2)))
    if width <= 0 or height <= 0:
        raise argparse.ArgumentTypeError("canvas width and height must be positive")
    return width, height


def parse_scale(value: str) -> float:
    try:
        scale = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("scale must be a positive finite number") from exc
    if not math.isfinite(scale) or scale <= 0:
        raise argparse.ArgumentTypeError("scale must be a positive finite number")
    return scale


def default_min_margin(canvas: tuple[int, int]) -> int:
    return max(1, round(canvas[1] * MARGIN_RATIO))


def round_up(value: float, step: int = 16) -> int:
    return int(math.ceil(value / step) * step)


def alpha_bbox(img: Image.Image) -> tuple[int, int, int, int] | None:
    return img.convert("RGBA").getchannel("A").getbbox()


def remove_key(sheet: Path, alpha_sheet: Path) -> None:
    alpha_sheet.parent.mkdir(parents=True, exist_ok=True)
    args = argparse.Namespace(
        input=str(sheet),
        out=str(alpha_sheet),
        key_color="#00ff00",
        tolerance=12,
        auto_key="border",
        soft_matte=True,
        transparent_threshold=12.0,
        opaque_threshold=220.0,
        edge_feather=0.0,
        edge_contract=0,
        spill_cleanup=True,
        force=True,
    )
    chroma_key._validate_args(args)
    chroma_key._remove_chroma_key(args)


def remove_magenta_spill(img: Image.Image) -> Image.Image:
    img = img.convert("RGBA")
    px = img.load()
    for y in range(img.height):
        for x in range(img.width):
            r, g, b, a = px[x, y]
            is_key_core = r > 170 and b > 150 and g < 115 and (r + b - 2 * g) > 220
            is_key_fringe = r > 235 and b > 235 and g < 190 and abs(r - b) < 35
            is_low_alpha_key = a < 32 and r > 100 and b > 100 and g < 180 and abs(r - b) < 90
            if a and (is_key_core or is_key_fringe or is_low_alpha_key):
                px[x, y] = (0, 0, 0, 0)
    return img


def keep_largest_alpha_component(img: Image.Image) -> Image.Image:
    img = img.convert("RGBA")
    alpha = img.getchannel("A")
    width, height = img.size
    alpha_px = alpha.load()
    visited = bytearray(width * height)
    largest: list[int] = []

    def idx(x: int, y: int) -> int:
        return y * width + x

    for y in range(height):
        for x in range(width):
            start = idx(x, y)
            if visited[start] or alpha_px[x, y] <= ALPHA_THRESHOLD:
                continue
            visited[start] = 1
            q: deque[tuple[int, int]] = deque([(x, y)])
            component: list[int] = [start]
            while q:
                cx, cy = q.popleft()
                for nx, ny in ((cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)):
                    if nx < 0 or nx >= width or ny < 0 or ny >= height:
                        continue
                    n = idx(nx, ny)
                    if visited[n] or alpha_px[nx, ny] <= ALPHA_THRESHOLD:
                        continue
                    visited[n] = 1
                    q.append((nx, ny))
                    component.append(n)
            if len(component) > len(largest):
                largest = component

    if not largest:
        return img

    keep = bytearray(width * height)
    for n in largest:
        keep[n] = 1

    out = img.copy()
    out_alpha = out.getchannel("A")
    out_alpha_px = out_alpha.load()
    for y in range(height):
        row = y * width
        for x in range(width):
            if not keep[row + x]:
                out_alpha_px[x, y] = 0
    out.putalpha(out_alpha)
    return out


def alpha_components(img: Image.Image) -> list[tuple[list[int], tuple[int, int, int, int], int]]:
    img = img.convert("RGBA")
    alpha = img.getchannel("A")
    width, height = img.size
    alpha_px = alpha.load()
    visited = bytearray(width * height)
    components: list[tuple[list[int], tuple[int, int, int, int], int]] = []

    def idx(x: int, y: int) -> int:
        return y * width + x

    for y in range(height):
        for x in range(width):
            start = idx(x, y)
            if visited[start] or alpha_px[x, y] <= ALPHA_THRESHOLD:
                continue
            visited[start] = 1
            q: deque[tuple[int, int]] = deque([(x, y)])
            component: list[int] = [start]
            min_x = max_x = x
            min_y = max_y = y
            while q:
                cx, cy = q.popleft()
                min_x = min(min_x, cx)
                max_x = max(max_x, cx)
                min_y = min(min_y, cy)
                max_y = max(max_y, cy)
                for nx, ny in ((cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)):
                    if nx < 0 or nx >= width or ny < 0 or ny >= height:
                        continue
                    n = idx(nx, ny)
                    if visited[n] or alpha_px[nx, ny] <= ALPHA_THRESHOLD:
                        continue
                    visited[n] = 1
                    q.append((nx, ny))
                    component.append(n)
            components.append((component, (min_x, min_y, max_x + 1, max_y + 1), len(component)))
    return components


def alpha_components_8(img: Image.Image) -> list[tuple[list[int], tuple[int, int, int, int], int]]:
    """Return alpha components labelled with 8-neighbour connectivity."""
    img = img.convert("RGBA")
    alpha = img.getchannel("A")
    width, height = img.size
    alpha_px = alpha.load()
    visited = bytearray(width * height)
    components: list[tuple[list[int], tuple[int, int, int, int], int]] = []

    def idx(x: int, y: int) -> int:
        return y * width + x

    for y in range(height):
        for x in range(width):
            start = idx(x, y)
            if visited[start] or alpha_px[x, y] <= ALPHA_THRESHOLD:
                continue
            visited[start] = 1
            q: deque[tuple[int, int]] = deque([(x, y)])
            component: list[int] = [start]
            min_x = max_x = x
            min_y = max_y = y
            while q:
                cx, cy = q.popleft()
                min_x = min(min_x, cx)
                max_x = max(max_x, cx)
                min_y = min(min_y, cy)
                max_y = max(max_y, cy)
                for ny in range(cy - 1, cy + 2):
                    for nx in range(cx - 1, cx + 2):
                        if (nx == cx and ny == cy) or nx < 0 or nx >= width or ny < 0 or ny >= height:
                            continue
                        n = idx(nx, ny)
                        if visited[n] or alpha_px[nx, ny] <= ALPHA_THRESHOLD:
                            continue
                        visited[n] = 1
                        q.append((nx, ny))
                        component.append(n)
            components.append((component, (min_x, min_y, max_x + 1, max_y + 1), len(component)))
    return components


def split_components(img: Image.Image, count: int) -> list[Image.Image]:
    """Split a sheet into frame-sized images by alpha-connected subjects."""
    if count <= 0:
        raise ValueError("component split count must be positive")

    source = remove_magenta_spill(img.convert("RGBA"))
    detected = sorted(
        alpha_components_8(source),
        key=lambda item: (-item[2], item[1][1], item[1][0]),
    )
    if len(detected) < count:
        raise ValueError(
            f"components split detected {len(detected)} alpha domains; expected {count} frame domains"
        )

    mains = detected[:count]
    fragments = detected[count:]
    smallest_main_area = min(item[2] for item in mains)
    fragment_ceiling = max(32, round(smallest_main_area * 0.45))
    unexpected_mains = [item for item in fragments if item[2] > fragment_ceiling]
    if unexpected_mains:
        major_count = count + len(unexpected_mains)
        raise ValueError(
            "components split detected "
            f"{major_count} major alpha domains ({len(detected)} total); expected {count}"
        )

    groups: list[list[tuple[list[int], tuple[int, int, int, int], int]]] = [
        [item] for item in mains
    ]
    main_centers = [
        ((item[1][0] + item[1][2]) / 2, (item[1][1] + item[1][3]) / 2)
        for item in mains
    ]
    for fragment in fragments:
        bbox = fragment[1]
        fx = (bbox[0] + bbox[2]) / 2
        fy = (bbox[1] + bbox[3]) / 2
        nearest = min(
            range(len(main_centers)),
            key=lambda index: (
                (main_centers[index][0] - fx) ** 2 + (main_centers[index][1] - fy) ** 2,
                index,
            ),
        )
        groups[nearest].append(fragment)

    source_pixels = source.load()
    width = source.width
    framed: list[tuple[float, float, int, Image.Image]] = []
    for index, group in enumerate(groups):
        left = min(item[1][0] for item in group)
        top = min(item[1][1] for item in group)
        right = max(item[1][2] for item in group)
        bottom = max(item[1][3] for item in group)
        frame = Image.new("RGBA", (right - left, bottom - top), (0, 0, 0, 0))
        frame_pixels = frame.load()
        for component, _bbox, _area in group:
            for pixel_index in component:
                x = pixel_index % width
                y = pixel_index // width
                frame_pixels[x - left, y - top] = source_pixels[x, y]
        main_bbox = group[0][1]
        cx = (main_bbox[0] + main_bbox[2]) / 2
        cy = (main_bbox[1] + main_bbox[3]) / 2
        framed.append((cx, cy, index, frame))

    heights = sorted(item[1][3] - item[1][1] for item in mains)
    median_height = heights[len(heights) // 2]
    row_threshold = max(2.0, median_height * 0.5)
    bands: list[list[tuple[float, float, int, Image.Image]]] = []
    for item in sorted(framed, key=lambda value: (value[1], value[0], value[2])):
        if not bands:
            bands.append([item])
            continue
        band_cy = sum(value[1] for value in bands[-1]) / len(bands[-1])
        if item[1] - band_cy > row_threshold:
            bands.append([item])
        else:
            bands[-1].append(item)

    ordered: list[Image.Image] = []
    for band in bands:
        ordered.extend(item[3] for item in sorted(band, key=lambda value: (value[0], value[1], value[2])))
    if len(ordered) != count:
        raise ValueError(
            f"components split produced {len(ordered)} frames from {len(detected)} alpha domains; expected {count}"
        )
    return ordered


def load_frame_directory(frames_dir: Path, expected_count: int | None) -> list[Image.Image]:
    if not frames_dir.is_dir() or frames_dir.is_symlink():
        raise ValueError(f"frames directory is not a normal directory: {frames_dir}")
    paths = sorted(
        (
            path
            for path in frames_dir.iterdir()
            if path.is_file() and not path.is_symlink() and path.suffix.lower() == ".png"
        ),
        key=lambda path: (path.name.casefold(), path.name),
    )
    if not paths:
        raise ValueError(f"frames directory contains no PNG files: {frames_dir}")
    if expected_count is not None and len(paths) != expected_count:
        raise ValueError(
            f"frames directory contains {len(paths)} PNG files; expected {expected_count}"
        )
    return [Image.open(path).convert("RGBA") for path in paths]


def prepare_component_frames(
    sheet: Path,
    frames_dir: Path,
    *,
    count: int,
) -> list[Path]:
    if count <= 0:
        raise ValueError("component split count must be positive")
    created_frames_dir = False
    try:
        frames_dir.mkdir(parents=True, exist_ok=False)
        created_frames_dir = True
        alpha_sheet = frames_dir / "_alpha.png"
        remove_key(sheet, alpha_sheet)
        with Image.open(alpha_sheet) as image:
            cells = split_components(image.convert("RGBA"), count)
        paths = [
            frames_dir / f"frame_{index:04d}.png"
            for index in range(count)
        ]
        for path, cell in zip(paths, cells):
            cell.convert("RGBA").save(path)
        alpha_sheet.unlink()
        if any(
            not path.is_file()
            or path.is_symlink()
            or path.parent != frames_dir
            for path in paths
        ):
            raise ValueError("prepared component frames must be normal files in frames_dir")
        return paths
    except Exception:
        if created_frames_dir:
            shutil.rmtree(frames_dir, ignore_errors=True)
        raise


def keep_component_near(img: Image.Image, target_x: float, target_y: float) -> Image.Image:
    """Keep the alpha component closest to a target point inside this crop."""
    img = img.convert("RGBA")
    comps = [item for item in alpha_components(img) if item[2] > 32]
    if not comps:
        return img

    def score(item: tuple[list[int], tuple[int, int, int, int], int]) -> tuple[float, float]:
        _component, bbox, area = item
        cx = (bbox[0] + bbox[2]) / 2
        cy = (bbox[1] + bbox[3]) / 2
        dist2 = (cx - target_x) ** 2 + (cy - target_y) ** 2
        # Prefer proximity, then larger area for tiny detached particles near center.
        return (dist2, -area)

    component, _bbox, _area = min(comps, key=score)
    width, height = img.size
    keep = bytearray(width * height)
    for n in component:
        keep[n] = 1

    out = img.copy()
    out_alpha = out.getchannel("A")
    out_alpha_px = out_alpha.load()
    for y in range(height):
        row = y * width
        for x in range(width):
            if not keep[row + x]:
                out_alpha_px[x, y] = 0
    out.putalpha(out_alpha)
    return out


def remove_components_closer_to_neighbors(
    img: Image.Image,
    own_target: tuple[float, float],
    neighbor_targets: list[tuple[float, float]],
    min_area: int = 220,
) -> Image.Image:
    """Drop sizeable leftover components that belong to neighboring cells.

    Unlike keep_component_near(), this preserves detached spell particles and
    weapon glints. It only removes components whose center is clearly closer to
    a neighboring body target than to this frame's own body target.
    """
    if not neighbor_targets:
        return img
    img = img.convert("RGBA")
    comps = alpha_components(img)
    if not comps:
        return img

    width, height = img.size
    remove = bytearray(width * height)
    own_x, own_y = own_target

    for component, bbox, area in comps:
        if area < min_area:
            continue
        cx = (bbox[0] + bbox[2]) / 2
        cy = (bbox[1] + bbox[3]) / 2
        own_dist2 = (cx - own_x) ** 2 + (cy - own_y) ** 2
        neighbor_dist2 = min((cx - nx) ** 2 + (cy - ny) ** 2 for nx, ny in neighbor_targets)
        if neighbor_dist2 < own_dist2 * 0.85:
            for n in component:
                remove[n] = 1

    if not any(remove):
        return img

    out = img.copy()
    alpha = out.getchannel("A")
    alpha_px = alpha.load()
    for y in range(height):
        row = y * width
        for x in range(width):
            if remove[row + x]:
                alpha_px[x, y] = 0
    out.putalpha(alpha)
    return out


def split_cells(img: Image.Image, count: int, cols: int | None, rows: int) -> list[Image.Image]:
    cols = cols or count
    if cols * rows < count:
        raise ValueError(f"grid too small: cols={cols}, rows={rows}, count={count}")
    cell_w = img.width // cols
    cell_h = img.height // rows
    cells: list[Image.Image] = []
    for i in range(count):
        col = i % cols
        row = i // cols
        left = col * cell_w
        top = row * cell_h
        right = img.width if col == cols - 1 else (col + 1) * cell_w
        bottom = img.height if row == rows - 1 else (row + 1) * cell_h
        cell = img.crop((left, top, right, bottom))
        cell = remove_magenta_spill(cell)
        cell = keep_largest_alpha_component(cell)
        cells.append(cell)
    return cells


def split_cells_overlap(
    img: Image.Image,
    count: int,
    cols: int | None,
    rows: int,
    overlap_x: int | None = None,
    overlap_y: int | None = None,
) -> list[Image.Image]:
    cols = cols or count
    if cols * rows < count:
        raise ValueError(f"grid too small: cols={cols}, rows={rows}, count={count}")
    cell_w = img.width // cols
    cell_h = img.height // rows
    ox = overlap_x if overlap_x is not None else max(48, cell_w // 3)
    oy = overlap_y if overlap_y is not None else max(48, cell_h // 4)
    cells: list[Image.Image] = []
    for i in range(count):
        col = i % cols
        row = i // cols
        cell_left = col * cell_w
        cell_top = row * cell_h
        cell_right = img.width if col == cols - 1 else (col + 1) * cell_w
        cell_bottom = img.height if row == rows - 1 else (row + 1) * cell_h
        left = max(0, cell_left - ox)
        top = max(0, cell_top - oy)
        right = min(img.width, cell_right + ox)
        bottom = min(img.height, cell_bottom + oy)
        cell = img.crop((left, top, right, bottom))
        cell = remove_magenta_spill(cell)
        target_x = ((cell_left + cell_right) / 2) - left
        target_y = ((cell_top + cell_bottom) / 2) - top
        cell = keep_component_near(cell, target_x, target_y)
        cells.append(cell)
    return cells


def split_cells_overlap_clean(
    img: Image.Image,
    count: int,
    cols: int | None,
    rows: int,
    overlap_x: int | None = None,
    overlap_y: int | None = None,
    neighbor_pad: int = 12,
) -> list[Image.Image]:
    """Recover cross-cell weapons while removing neighboring frame bodies.

    AI-generated action sheets often let weapons/effects cross a fixed grid cut.
    A plain fixed crop truncates those pixels; a plain overlapped crop can bring
    in the neighboring character. This mode expands the crop, erases estimated
    neighboring body bboxes, then keeps the component nearest this frame's body.
    """
    cols = cols or count
    if cols * rows < count:
        raise ValueError(f"grid too small: cols={cols}, rows={rows}, count={count}")

    cell_w = img.width // cols
    cell_h = img.height // rows
    ox = overlap_x if overlap_x is not None else max(64, cell_w // 2)
    oy = overlap_y if overlap_y is not None else max(48, cell_h // 4)

    rects: list[tuple[int, int, int, int]] = []
    body_bboxes_abs: list[tuple[int, int, int, int] | None] = []
    for i in range(count):
        col = i % cols
        row = i // cols
        left = col * cell_w
        top = row * cell_h
        right = img.width if col == cols - 1 else (col + 1) * cell_w
        bottom = img.height if row == rows - 1 else (row + 1) * cell_h
        rects.append((left, top, right, bottom))

        cell = remove_magenta_spill(img.crop((left, top, right, bottom)))
        main = keep_largest_alpha_component(cell)
        bbox = body_mask_bbox(main) or alpha_bbox(main)
        if bbox:
            body_bboxes_abs.append((left + bbox[0], top + bbox[1], left + bbox[2], top + bbox[3]))
        else:
            body_bboxes_abs.append(None)

    cells: list[Image.Image] = []
    for i, (cell_left, cell_top, cell_right, cell_bottom) in enumerate(rects):
        left = max(0, cell_left - ox)
        top = max(0, cell_top - oy)
        right = min(img.width, cell_right + ox)
        bottom = min(img.height, cell_bottom + oy)
        cell = remove_magenta_spill(img.crop((left, top, right, bottom)))

        alpha = cell.getchannel("A")
        alpha_px = alpha.load()
        for j, bbox in enumerate(body_bboxes_abs):
            if i == j or not bbox:
                continue
            erase_left = max(0, bbox[0] - left - neighbor_pad)
            erase_top = max(0, bbox[1] - top - neighbor_pad)
            erase_right = min(cell.width, bbox[2] - left + neighbor_pad)
            erase_bottom = min(cell.height, bbox[3] - top + neighbor_pad)
            if erase_left >= erase_right or erase_top >= erase_bottom:
                continue
            for yy in range(erase_top, erase_bottom):
                for xx in range(erase_left, erase_right):
                    alpha_px[xx, yy] = 0
        cell.putalpha(alpha)

        own_bbox = body_bboxes_abs[i]
        if own_bbox:
            own_target_abs = ((own_bbox[0] + own_bbox[2]) / 2, (own_bbox[1] + own_bbox[3]) / 2)
            target_x = own_target_abs[0] - left
            target_y = own_target_abs[1] - top
        else:
            own_target_abs = ((cell_left + cell_right) / 2, (cell_top + cell_bottom) / 2)
            target_x = ((cell_left + cell_right) / 2) - left
            target_y = ((cell_top + cell_bottom) / 2) - top
        neighbor_targets = []
        for j, bbox in enumerate(body_bboxes_abs):
            if i == j or not bbox:
                continue
            nx = ((bbox[0] + bbox[2]) / 2) - left
            ny = ((bbox[1] + bbox[3]) / 2) - top
            if -cell.width <= nx <= cell.width * 2 and -cell.height <= ny <= cell.height * 2:
                neighbor_targets.append((nx, ny))
        cell = remove_components_closer_to_neighbors(cell, (target_x, target_y), neighbor_targets)
        cell = keep_component_near(cell, target_x, target_y)
        cells.append(cell)
    return cells


def split_cells_bodyaware(
    img: Image.Image,
    count: int,
    cols: int | None,
    rows: int,
    overlap_x: int | None = None,
    overlap_y: int | None = None,
    neighbor_pad: int = 12,
) -> list[Image.Image]:
    """Recover cross-cell attack effects without dropping detached components.

    This is stricter than a plain overlapped crop, because it erases estimated
    neighboring bodies before cleanup. It is also safer than overlap-clean for
    attack frames, because it keeps detached sword trails, spell bursts, arrows,
    and impact sparks that are not connected to the character body.
    """
    cols = cols or count
    if cols * rows < count:
        raise ValueError(f"grid too small: cols={cols}, rows={rows}, count={count}")

    cell_w = img.width // cols
    cell_h = img.height // rows
    ox = overlap_x if overlap_x is not None else max(64, cell_w // 2)
    oy = overlap_y if overlap_y is not None else max(48, cell_h // 4)

    rects: list[tuple[int, int, int, int]] = []
    body_bboxes_abs: list[tuple[int, int, int, int] | None] = []
    for i in range(count):
        col = i % cols
        row = i // cols
        left = col * cell_w
        top = row * cell_h
        right = img.width if col == cols - 1 else (col + 1) * cell_w
        bottom = img.height if row == rows - 1 else (row + 1) * cell_h
        rects.append((left, top, right, bottom))

        cell = remove_magenta_spill(img.crop((left, top, right, bottom)))
        main = keep_largest_alpha_component(cell)
        bbox = body_mask_bbox(main) or alpha_bbox(main)
        if bbox:
            body_bboxes_abs.append((left + bbox[0], top + bbox[1], left + bbox[2], top + bbox[3]))
        else:
            body_bboxes_abs.append(None)

    cells: list[Image.Image] = []
    for i, (cell_left, cell_top, cell_right, cell_bottom) in enumerate(rects):
        left = max(0, cell_left - ox)
        top = max(0, cell_top - oy)
        right = min(img.width, cell_right + ox)
        bottom = min(img.height, cell_bottom + oy)
        cell = remove_magenta_spill(img.crop((left, top, right, bottom)))

        alpha = cell.getchannel("A")
        alpha_px = alpha.load()
        for j, bbox in enumerate(body_bboxes_abs):
            if i == j or not bbox:
                continue
            erase_left = max(0, bbox[0] - left - neighbor_pad)
            erase_top = max(0, bbox[1] - top - neighbor_pad)
            erase_right = min(cell.width, bbox[2] - left + neighbor_pad)
            erase_bottom = min(cell.height, bbox[3] - top + neighbor_pad)
            if erase_left >= erase_right or erase_top >= erase_bottom:
                continue
            for yy in range(erase_top, erase_bottom):
                for xx in range(erase_left, erase_right):
                    alpha_px[xx, yy] = 0
        cell.putalpha(alpha)

        own_bbox = body_bboxes_abs[i]
        if own_bbox:
            target_x = ((own_bbox[0] + own_bbox[2]) / 2) - left
            target_y = ((own_bbox[1] + own_bbox[3]) / 2) - top
        else:
            target_x = ((cell_left + cell_right) / 2) - left
            target_y = ((cell_top + cell_bottom) / 2) - top

        neighbor_targets = []
        for j, bbox in enumerate(body_bboxes_abs):
            if i == j or not bbox:
                continue
            nx = ((bbox[0] + bbox[2]) / 2) - left
            ny = ((bbox[1] + bbox[3]) / 2) - top
            if -cell.width <= nx <= cell.width * 2 and -cell.height <= ny <= cell.height * 2:
                neighbor_targets.append((nx, ny))
        cell = remove_components_closer_to_neighbors(cell, (target_x, target_y), neighbor_targets, min_area=24)
        cells.append(cell)
    return cells


def boundary_alpha_hits(img: Image.Image, count: int, cols: int | None, rows: int, band: int = 2) -> list[dict[str, int | str]]:
    cols = cols or count
    if cols * rows < count:
        raise ValueError(f"grid too small: cols={cols}, rows={rows}, count={count}")
    alpha = img.convert("RGBA").getchannel("A")
    hits: list[dict[str, int | str]] = []
    cell_w = img.width // cols
    cell_h = img.height // rows
    for i in range(1, cols):
        x = i * cell_w
        total = 0
        for xx in range(max(0, x - band), min(img.width, x + band + 1)):
            for y in range(img.height):
                if alpha.getpixel((xx, y)) > ALPHA_THRESHOLD:
                    total += 1
        hits.append({"axis": "x", "index": i, "pos": x, "hits": total})
    for i in range(1, rows):
        y = i * cell_h
        total = 0
        for yy in range(max(0, y - band), min(img.height, y + band + 1)):
            for x in range(img.width):
                if alpha.getpixel((x, yy)) > ALPHA_THRESHOLD:
                    total += 1
        hits.append({"axis": "y", "index": i, "pos": y, "hits": total})
    return hits


def body_mask_bbox(img: Image.Image) -> tuple[int, int, int, int] | None:
    """Estimate body bbox while ignoring bright fan/weapon protrusions."""
    img = img.convert("RGBA")
    mask = Image.new("L", img.size, 0)
    px = img.load()
    mp = mask.load()
    for y in range(img.height):
        for x in range(img.width):
            r, g, b, a = px[x, y]
            if a <= 20:
                continue
            brightness = (r + g + b) / 3
            # Keeps dark robes/armor and saturated colored body parts; drops pale fans, bright spell glints.
            if brightness < 170 or (b > r + 15 and brightness < 210) or (r > b + 20 and brightness < 205):
                mp[x, y] = 255
    return mask.getbbox() or alpha_bbox(img)


def reference_geometry(
    cells: list[Image.Image],
    source: Image.Image | None,
    body_aware: bool,
    canvas_size: tuple[int, int],
    min_margin: int,
) -> tuple[int, float, int]:
    if source is not None:
        bbox = body_mask_bbox(source) if body_aware else alpha_bbox(source)
        if bbox is None:
            raise ValueError("source has no body bbox" if body_aware else "source has no alpha bbox")
        return bbox[3] - bbox[1], (bbox[0] + bbox[2]) / 2, bbox[3]

    candidates = [body_mask_bbox(cell) or alpha_bbox(cell) for cell in cells]
    usable = [bbox for bbox in candidates if bbox is not None]
    if not usable:
        raise ValueError("no non-empty frame is available for self-reference")
    tallest = max(usable, key=lambda bbox: bbox[3] - bbox[1])
    return tallest[3] - tallest[1], canvas_size[0] / 2, canvas_size[1] - min_margin


def scale_whole_to_bbox_height(img: Image.Image, bbox: tuple[int, int, int, int], target_h: int) -> tuple[Image.Image, tuple[int, int, int, int], float]:
    source_h = max(1, bbox[3] - bbox[1])
    scale = target_h / source_h
    new_size = (max(1, round(img.width * scale)), max(1, round(img.height * scale)))
    scaled = img.resize(new_size, Image.Resampling.LANCZOS)
    scaled_bbox = tuple(round(v * scale) for v in bbox)
    return scaled, scaled_bbox, scale


def measure_fixed_canvas_scale(
    cells: list[Image.Image],
    canvas_size: tuple[int, int],
    min_margin: int,
) -> float:
    frame_bboxes = [alpha_bbox(cell) for cell in cells]
    usable = [bbox for bbox in frame_bboxes if bbox is not None]
    if not usable:
        raise ValueError("fixed canvas validation failed: every frame is empty")
    widest_w = max(bbox[2] - bbox[0] for bbox in usable)
    tallest_h = max(bbox[3] - bbox[1] for bbox in usable)
    usable_w = canvas_size[0] - min_margin * 2
    usable_h = canvas_size[1] - min_margin * 2
    if usable_w <= 0 or usable_h <= 0:
        raise ValueError("fixed canvas margin leaves no usable area")
    return min(
        usable_w / max(1, widest_w),
        usable_h / max(1, tallest_h),
    )


def process_standard(
    cells: list[Image.Image],
    source: Image.Image | None,
    out_dir: Path,
    name_prefix: str,
    state: str,
    canvas_size: tuple[int, int],
    min_margin: int,
    fixed_canvas: bool = False,
    fixed_scale: float | None = None,
) -> tuple[list[dict[str, object]], float | None]:
    if fixed_canvas and fixed_scale is not None:
        if source is not None:
            source_bbox = alpha_bbox(source)
            if source_bbox is None:
                raise ValueError("source has no alpha bbox")
            src_h = source_bbox[3] - source_bbox[1]
            src_cx = (source_bbox[0] + source_bbox[2]) / 2
            src_bottom = source_bbox[3]
        else:
            src_h = 0
            src_cx = canvas_size[0] / 2
            src_bottom = canvas_size[1] - min_margin
    else:
        src_h, src_cx, src_bottom = reference_geometry(
            cells,
            source,
            body_aware=False,
            canvas_size=canvas_size,
            min_margin=min_margin,
        )
    records: list[dict[str, object]] = []

    if fixed_canvas:
        frame_bboxes = [alpha_bbox(cell) for cell in cells]
        usable = [bbox for bbox in frame_bboxes if bbox is not None]
        if not usable:
            raise ValueError("fixed canvas validation failed: every frame is empty")
        tallest_h = max(bbox[3] - bbox[1] for bbox in usable)
        if fixed_scale is not None:
            uniform_scale = fixed_scale
        elif source is not None:
            uniform_scale = src_h / max(1, tallest_h)
        else:
            uniform_scale = measure_fixed_canvas_scale(cells, canvas_size, min_margin)
        prepared: list[tuple[Path, Image.Image, dict[str, object]]] = []

        for i, (cell, frame_bbox) in enumerate(zip(cells, frame_bboxes)):
            out_path = out_dir / f"{name_prefix}_{state}_{i}.png"
            if frame_bbox is None:
                records.append(
                    {
                        "frame": i,
                        "canvas_w": canvas_size[0],
                        "canvas_h": canvas_size[1],
                        "file": out_path.name,
                        "passed": False,
                        "reason": "empty",
                    }
                )
                continue

            # Without an explicit reference frame, transparent source padding
            # has no anchoring meaning.  Crop it before resampling: resizing a
            # padded cell can make Lanczos create a faint fringe outside the
            # measured bbox and falsely fail the fixed-canvas margin check.
            scale_source = cell.crop(frame_bbox) if source is None else cell
            if abs(uniform_scale - 1.0) < 1e-9:
                scaled = scale_source.copy()
            else:
                scaled = scale_source.resize(
                    (
                        max(1, round(scale_source.width * uniform_scale)),
                        max(1, round(scale_source.height * uniform_scale)),
                    ),
                    Image.Resampling.LANCZOS,
                )
            scaled_bbox = alpha_bbox(scaled)
            if scaled_bbox is None:
                records.append(
                    {
                        "frame": i,
                        "canvas_w": canvas_size[0],
                        "canvas_h": canvas_size[1],
                        "file": out_path.name,
                        "passed": False,
                        "reason": "empty_after_scale",
                    }
                )
                continue

            frame_cx = (scaled_bbox[0] + scaled_bbox[2]) / 2
            frame_bottom = scaled_bbox[3]
            x = round(src_cx - frame_cx)
            y = round(src_bottom - frame_bottom)
            placed_bbox = (
                scaled_bbox[0] + x,
                scaled_bbox[1] + y,
                scaled_bbox[2] + x,
                scaled_bbox[3] + y,
            )
            margins = (
                placed_bbox[0],
                placed_bbox[1],
                canvas_size[0] - placed_bbox[2],
                canvas_size[1] - placed_bbox[3],
            )
            passed = min(margins) >= min_margin
            record = {
                "frame": i,
                "canvas_w": canvas_size[0],
                "canvas_h": canvas_size[1],
                "bbox_w": scaled_bbox[2] - scaled_bbox[0],
                "bbox_h": scaled_bbox[3] - scaled_bbox[1],
                "cx_delta": round(((placed_bbox[0] + placed_bbox[2]) / 2) - src_cx, 2),
                "bottom_delta": placed_bbox[3] - src_bottom,
                "left": margins[0],
                "right": margins[2],
                "top": margins[1],
                "bottom": margins[3],
                "scale": round(uniform_scale, 4),
                "passed": passed,
                "file": out_path.name,
            }
            if not passed:
                record["reason"] = "content_with_margin_exceeds_canvas"
            records.append(record)

            canvas = Image.new("RGBA", canvas_size, (0, 0, 0, 0))
            canvas.alpha_composite(scaled, (x, y))
            prepared.append((out_path, canvas, record))

        failures = [record for record in records if record.get("passed") is not True]
        if failures:
            failed_indexes = ", ".join(str(record["frame"]) for record in failures)
            raise ValueError(
                "fixed canvas validation failed for frame(s) "
                f"{failed_indexes}: content plus {min_margin}px margin does not fit "
                f"{canvas_size[0]}x{canvas_size[1]}; 重生更小身高 / 更大留白的图集"
            )
        for out_path, canvas, _record in prepared:
            canvas.save(out_path)
        return records, uniform_scale

    for i, cell in enumerate(cells):
        frame_bbox = alpha_bbox(cell)
        canvas = Image.new("RGBA", canvas_size, (0, 0, 0, 0))
        if frame_bbox is None:
            out_path = out_dir / f"{name_prefix}_{state}_{i}.png"
            canvas.save(out_path)
            records.append({"frame": i, "file": out_path.name, "passed": False, "reason": "empty"})
            continue

        scaled, scaled_bbox, scale = scale_whole_to_bbox_height(cell, frame_bbox, src_h)
        full_bbox = alpha_bbox(scaled)
        if full_bbox is None:
            raise ValueError(f"empty scaled frame {i}")

        # Non-attack frames keep the old fit-to-canvas behavior outside fixed mode.
        target_w = full_bbox[2] - full_bbox[0]
        target_h = full_bbox[3] - full_bbox[1]
        cap = min(
            (canvas_size[0] - 2 * min_margin) / target_w,
            (canvas_size[1] - 2 * min_margin) / target_h,
            1.0,
        )
        if cap < 1.0:
            scaled = scaled.resize((max(1, round(scaled.width * cap)), max(1, round(scaled.height * cap))), Image.Resampling.LANCZOS)
            scaled_bbox = tuple(round(v * cap) for v in scaled_bbox)
            scale *= cap

        # Align from the final alpha bbox after all resize operations. Rounding and
        # antialiasing can move the visible edge a few pixels away from the scaled
        # source bbox, which is enough to make the unit footline jitter.
        final_scaled_bbox = alpha_bbox(scaled)
        if final_scaled_bbox is None:
            raise ValueError(f"empty scaled frame {i}")
        frame_cx = (final_scaled_bbox[0] + final_scaled_bbox[2]) / 2
        frame_bottom = final_scaled_bbox[3]
        x = round(src_cx - frame_cx)
        y = round(src_bottom - frame_bottom)
        canvas.alpha_composite(scaled, (x, y))

        out_path = out_dir / f"{name_prefix}_{state}_{i}.png"
        canvas.save(out_path)
        out_bbox = alpha_bbox(canvas)
        passed = out_bbox is not None
        if out_bbox:
            cx = (out_bbox[0] + out_bbox[2]) / 2
            bottom = out_bbox[3]
            margins = (
                out_bbox[0],
                out_bbox[1],
                canvas_size[0] - out_bbox[2],
                canvas_size[1] - out_bbox[3],
            )
            passed = abs(cx - src_cx) <= 1.5 and abs(bottom - src_bottom) <= 2 and min(margins) >= 0
            records.append(
                {
                    "frame": i,
                    "canvas_w": canvas_size[0],
                    "canvas_h": canvas_size[1],
                    "bbox_w": out_bbox[2] - out_bbox[0],
                    "bbox_h": out_bbox[3] - out_bbox[1],
                    "cx_delta": round(cx - src_cx, 2),
                    "bottom_delta": bottom - src_bottom,
                    "left": margins[0],
                    "right": margins[2],
                    "top": margins[1],
                    "bottom": margins[3],
                    "scale": round(scale, 4),
                    "passed": passed,
                    "file": out_path.name,
                }
            )
    return records, None


def process_attack_overflow(
    cells: list[Image.Image],
    source: Image.Image | None,
    out_dir: Path,
    name_prefix: str,
    state: str,
    canvas_size: tuple[int, int],
    min_margin: int,
    min_canvas_w: int = 512,
) -> list[dict[str, object]]:
    src_body_h, _src_body_cx, src_body_bottom = reference_geometry(
        cells,
        source,
        body_aware=True,
        canvas_size=canvas_size,
        min_margin=min_margin,
    )
    src_bottom_margin = canvas_size[1] - src_body_bottom

    prepared: list[tuple[int, Image.Image, tuple[int, int, int, int], tuple[int, int, int, int]]] = []
    min_rel_x = min_rel_y = 10**9
    max_rel_x = max_rel_y = -10**9

    for i, cell in enumerate(cells):
        frame_body = body_mask_bbox(cell)
        frame_full = alpha_bbox(cell)
        if frame_body is None or frame_full is None:
            continue
        scaled, scaled_body, _scale = scale_whole_to_bbox_height(cell, frame_body, src_body_h)
        scaled_full = alpha_bbox(scaled)
        if scaled_full is None:
            continue
        body_cx = (scaled_body[0] + scaled_body[2]) / 2
        body_bottom = scaled_body[3]
        rel_left = scaled_full[0] - body_cx
        rel_right = scaled_full[2] - body_cx
        rel_top = scaled_full[1] - body_bottom
        rel_bottom = scaled_full[3] - body_bottom
        min_rel_x = min(min_rel_x, rel_left)
        max_rel_x = max(max_rel_x, rel_right)
        min_rel_y = min(min_rel_y, rel_top)
        max_rel_y = max(max_rel_y, rel_bottom)
        prepared.append((i, scaled, scaled_body, scaled_full))

    if not prepared:
        raise ValueError("no non-empty attack frames")

    half_width = max(abs(min_rel_x), abs(max_rel_x)) + min_margin
    canvas_w = max(canvas_size[0], min_canvas_w, round_up(half_width * 2))
    # Attack overflow currently expands horizontally only. Height remains the
    # normal battle-unit height so the unit never appears to jump upward.
    canvas_h = canvas_size[1]
    canvas_h = min(canvas_h, 768)
    body_target_cx = canvas_w / 2
    body_target_bottom = canvas_h - src_bottom_margin

    records: list[dict[str, object]] = []
    for i, scaled, scaled_body, _scaled_full in prepared:
        body_cx = (scaled_body[0] + scaled_body[2]) / 2
        body_bottom = scaled_body[3]
        x = round(body_target_cx - body_cx)
        y = round(body_target_bottom - body_bottom)
        canvas = Image.new("RGBA", (canvas_w, canvas_h), (0, 0, 0, 0))
        canvas.alpha_composite(scaled, (x, y))

        # Re-check the final mask after compositing. Resampling and body-mask
        # thresholds can move the visible body edge by a few pixels; a tiny
        # correction here prevents attack frames from jittering around the
        # bottom-center anchor.
        measured_body = body_mask_bbox(canvas)
        if measured_body:
            measured_cx = (measured_body[0] + measured_body[2]) / 2
            measured_bottom = measured_body[3]
            adjust_x = round(body_target_cx - measured_cx)
            adjust_y = round(body_target_bottom - measured_bottom)
            if adjust_x or adjust_y:
                canvas = Image.new("RGBA", (canvas_w, canvas_h), (0, 0, 0, 0))
                canvas.alpha_composite(scaled, (x + adjust_x, y + adjust_y))

        out_path = out_dir / f"{name_prefix}_{state}_{i}.png"
        canvas.save(out_path)

        out_full = alpha_bbox(canvas)
        out_body = body_mask_bbox(canvas)
        if out_full is None or out_body is None:
            records.append({"frame": i, "file": out_path.name, "passed": False, "reason": "empty"})
            continue
        body_cx_out = (out_body[0] + out_body[2]) / 2
        body_bottom_out = out_body[3]
        records.append(
            {
                "frame": i,
                "canvas_w": canvas_w,
                "canvas_h": canvas_h,
                "body_w": out_body[2] - out_body[0],
                "body_h": out_body[3] - out_body[1],
                "body_cx_delta": round(body_cx_out - body_target_cx, 2),
                "body_bottom_delta": body_bottom_out - body_target_bottom,
                "full_left": out_full[0],
                "full_right": canvas_w - out_full[2],
                "full_top": out_full[1],
                "full_bottom": canvas_h - out_full[3],
                "passed": abs(body_cx_out - body_target_cx) <= 1.5
                and abs(body_bottom_out - body_target_bottom) <= 2
                and out_full[0] >= min_margin
                and canvas_w - out_full[2] >= min_margin,
                "file": out_path.name,
            }
        )
    return records


def process_fixed_scale_overflow(
    cells: list[Image.Image],
    source: Image.Image | None,
    out_dir: Path,
    name_prefix: str,
    state: str,
    canvas_size: tuple[int, int],
    min_margin: int,
    min_canvas_w: int = 512,
) -> list[dict[str, object]]:
    """Expand horizontal canvas while keeping one constant sprite scale.

    Death frames can rotate from standing to lying down. Scaling each frame to
    match standing height would enlarge the lying poses, so this mode derives a
    single scale from the first usable frame and applies it to the whole set.
    """
    src_body_h, _src_body_cx, src_body_bottom = reference_geometry(
        cells,
        source,
        body_aware=True,
        canvas_size=canvas_size,
        min_margin=min_margin,
    )
    src_bottom_margin = canvas_size[1] - src_body_bottom

    first_body = None
    for cell in cells:
        first_body = body_mask_bbox(cell) or alpha_bbox(cell)
        if first_body is not None:
            break
    if first_body is None:
        raise ValueError("no non-empty fixed-scale frames")

    scale = src_body_h / max(1, first_body[3] - first_body[1])
    prepared: list[tuple[int, Image.Image, tuple[int, int, int, int]]] = []
    max_w = 0
    max_h = 0
    for i, cell in enumerate(cells):
        frame_full = alpha_bbox(cell)
        if frame_full is None:
            continue
        scaled = cell.resize(
            (max(1, round(cell.width * scale)), max(1, round(cell.height * scale))),
            Image.Resampling.LANCZOS,
        )
        scaled_full = alpha_bbox(scaled)
        if scaled_full is None:
            continue
        prepared.append((i, scaled, scaled_full))
        max_w = max(max_w, scaled_full[2] - scaled_full[0])
        max_h = max(max_h, scaled_full[3] - scaled_full[1])

    if not prepared:
        raise ValueError("no non-empty fixed-scale frames")

    canvas_w = max(canvas_size[0], min_canvas_w, round_up(max_w + 2 * min_margin))
    canvas_h = canvas_size[1]
    target_full_cx = canvas_w / 2
    target_full_bottom = canvas_h - src_bottom_margin

    records: list[dict[str, object]] = []
    for i, scaled, scaled_full in prepared:
        full_cx = (scaled_full[0] + scaled_full[2]) / 2
        full_bottom = scaled_full[3]
        x = round(target_full_cx - full_cx)
        y = round(target_full_bottom - full_bottom)
        canvas = Image.new("RGBA", (canvas_w, canvas_h), (0, 0, 0, 0))
        canvas.alpha_composite(scaled, (x, y))

        out_path = out_dir / f"{name_prefix}_{state}_{i}.png"
        canvas.save(out_path)

        out_full = alpha_bbox(canvas)
        out_body = body_mask_bbox(canvas) or out_full
        if out_full is None or out_body is None:
            records.append({"frame": i, "file": out_path.name, "passed": False, "reason": "empty"})
            continue
        body_cx_out = (out_body[0] + out_body[2]) / 2
        body_bottom_out = out_body[3]
        full_cx_out = (out_full[0] + out_full[2]) / 2
        records.append(
            {
                "frame": i,
                "canvas_w": canvas_w,
                "canvas_h": canvas_h,
                "body_w": out_body[2] - out_body[0],
                "body_h": out_body[3] - out_body[1],
                "body_cx_delta": round(body_cx_out - target_full_cx, 2),
                "body_bottom_delta": body_bottom_out - target_full_bottom,
                "full_left": out_full[0],
                "full_right": canvas_w - out_full[2],
                "full_top": out_full[1],
                "full_bottom": canvas_h - out_full[3],
                "passed": out_full[0] >= min_margin
                and canvas_w - out_full[2] >= min_margin
                and canvas_h - out_full[3] >= 0,
                "file": out_path.name,
            }
        )
    return records


def make_preview(frame_paths: list[Path], preview_path: Path, state: str) -> None:
    if not frame_paths:
        return
    frames = [Image.open(p).convert("RGBA") for p in frame_paths]
    cell_w, cell_h = 100, 120
    columns = min(12, len(frames))
    rows = math.ceil(len(frames) / columns)
    preview = Image.new("RGBA", (cell_w * columns, cell_h * rows), (245, 245, 245, 255))
    draw = ImageDraw.Draw(preview)
    for x in range(0, preview.width, 16):
        for y in range(0, preview.height, 16):
            if ((x // 16) + (y // 16)) % 2 == 0:
                draw.rectangle([x, y, x + 15, y + 15], fill=(222, 222, 222, 255))
    for i, frame in enumerate(frames):
        column = i % columns
        row = i // columns
        scale = min((cell_w - 10) / frame.width, (cell_h - 34) / frame.height)
        show = frame.resize((max(1, round(frame.width * scale)), max(1, round(frame.height * scale))), Image.Resampling.LANCZOS)
        x = column * cell_w + (cell_w - show.width) // 2
        y = row * cell_h + 5
        preview.alpha_composite(show, (x, y))
        draw.text(
            (column * cell_w + 5, (row + 1) * cell_h - 24),
            f"{state}_{i}",
            fill=(0, 0, 0, 255),
        )
    preview_path.parent.mkdir(parents=True, exist_ok=True)
    preview.convert("RGB").save(preview_path)


def write_validation(records: list[dict[str, object]], validation_path: Path) -> None:
    if not records:
        return
    keys: list[str] = []
    for record in records:
        for key in record:
            if key not in keys:
                keys.append(key)
    validation_path.parent.mkdir(parents=True, exist_ok=True)
    with validation_path.open("w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(keys) + "\n")
        for record in records:
            f.write("\t".join(str(record.get(key, "")) for key in keys) + "\n")


def sampled_key_color(sheet: Path) -> str:
    with Image.open(sheet) as image:
        red, green, blue = image.convert("RGB").getpixel((0, 0))
    return f"#{red:02x}{green:02x}{blue:02x}"


def write_json_result(
    json_path: Path,
    records: list[dict[str, object]],
    out_dir: Path,
    name_prefix: str,
    state: str,
    mode: str,
    key_color: str,
    preview_path: Path,
    validation_path: Path,
    expected_count: int,
    canvas_size: tuple[int, int],
    min_margin: int,
    mode_coerced: bool,
    scale: float | None,
) -> None:
    frames: list[dict[str, object]] = []
    for record in records:
        frame = dict(record)
        frame["i"] = frame.pop("frame")
        if "cx_delta" not in frame and "body_cx_delta" in frame:
            frame["cx_delta"] = frame["body_cx_delta"]
        if "bottom_delta" not in frame and "body_bottom_delta" in frame:
            frame["bottom_delta"] = frame["body_bottom_delta"]
        frames.append(frame)
    all_passed = len(frames) == expected_count and all(record.get("passed") is True for record in records)
    first = records[0] if records else {}
    payload = {
        "state": state,
        "mode": mode,
        "scale": scale,
        "base_dir": out_dir.name,
        "name_prefix": name_prefix,
        "key_color": key_color,
        "canvas_w": first.get("canvas_w", canvas_size[0]),
        "canvas_h": first.get("canvas_h", canvas_size[1]),
        "min_margin": min_margin,
        "mode_coerced": mode_coerced,
        "frames": frames,
        "preview": str(preview_path.resolve()),
        "validation": str(validation_path.resolve()),
        "all_passed": all_passed,
        "failures": [frame for frame in frames if frame.get("passed") is not True],
    }
    json_path.parent.mkdir(parents=True, exist_ok=True)
    json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--sheet")
    inputs.add_argument("--frames-dir")
    parser.add_argument("--alpha-sheet")
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--key", default=None)
    parser.add_argument("--name-prefix", default=None)
    parser.add_argument("--state", required=True)
    parser.add_argument("--count", type=int)
    parser.add_argument("--source", default=None)
    parser.add_argument("--cols", type=int, default=None)
    parser.add_argument("--rows", type=int, default=1)
    parser.add_argument(
        "--split-mode",
        choices=("cells", "components", "overlap", "overlap-clean", "bodyaware"),
        default="cells",
    )
    parser.add_argument("--overlap-x", type=int, default=None)
    parser.add_argument("--overlap-y", type=int, default=None)
    parser.add_argument("--neighbor-pad", type=int, default=12)
    parser.add_argument("--attack-min-width", type=int, default=512)
    parser.add_argument("--canvas", type=parse_canvas, default=BASE_CANVAS)
    parser.add_argument("--min-margin", type=int, default=None)
    parser.add_argument("--fixed-canvas", action="store_true")
    parser.add_argument("--scale", type=parse_scale, default=None)
    parser.add_argument(
        "--mode",
        choices=("standard", "attack-overflow", "fixed-scale-overflow"),
        default="standard",
    )
    parser.add_argument(
        "--boundary-alpha-limit",
        type=int,
        default=None,
        help="For sprite sheets, fail if any grid cut line has more alpha pixels than this. "
        "Defaults to 0 for attack-overflow and disabled for standard.",
    )
    parser.add_argument("--preview", required=True)
    parser.add_argument("--validation", required=True)
    parser.add_argument("--json", default=None)
    parser.add_argument("--raw-copy", default=None)
    args = parser.parse_args(argv)

    canvas_size = args.canvas
    min_margin = default_min_margin(canvas_size) if args.min_margin is None else args.min_margin
    if min_margin < 0:
        parser.error("--min-margin must be zero or greater")
    if canvas_size[0] <= min_margin * 2 or canvas_size[1] <= min_margin * 2:
        parser.error("--min-margin leaves no usable canvas area")
    if args.scale is not None and not args.fixed_canvas:
        parser.error("--scale requires --fixed-canvas")

    if not args.name_prefix and not args.key:
        parser.error("one of --name-prefix or --key is required")
    name_prefix = args.name_prefix or args.key

    if args.frames_dir:
        if args.alpha_sheet:
            parser.error("--alpha-sheet is only valid with --sheet")
        if args.raw_copy:
            parser.error("--raw-copy is only valid with --sheet")
        if args.count is not None and args.count <= 0:
            parser.error("--count must be positive")
        cells = load_frame_directory(Path(args.frames_dir), args.count)
        count = len(cells)
        key_color = "transparent"
    else:
        if not args.alpha_sheet:
            parser.error("--alpha-sheet is required with --sheet")
        if args.count is None or args.count <= 0:
            parser.error("--count must be positive and is required with --sheet")
        count = args.count
        sheet = Path(args.sheet)
        key_color = sampled_key_color(sheet)
        if args.raw_copy:
            raw_copy = Path(args.raw_copy)
            raw_copy.parent.mkdir(parents=True, exist_ok=True)
            if sheet.resolve() != raw_copy.resolve():
                shutil.copy2(sheet, raw_copy)
            sheet = raw_copy

        alpha_sheet = Path(args.alpha_sheet)
        remove_key(sheet, alpha_sheet)

        img = Image.open(alpha_sheet).convert("RGBA")
        boundary_limit = args.boundary_alpha_limit
        if boundary_limit is None and args.mode == "attack-overflow":
            boundary_limit = 0
        if boundary_limit is not None and args.split_mode == "cells":
            hits = boundary_alpha_hits(img, count, args.cols, args.rows)
            bad_hits = [hit for hit in hits if int(hit["hits"]) > boundary_limit]
            if bad_hits:
                for hit in hits:
                    print(f"boundary_alpha\t{hit['axis']}\t{hit['index']}\tpos={hit['pos']}\thits={hit['hits']}")
                raise ValueError(
                    "sheet grid boundary contains alpha pixels; regenerate with wider gutters "
                    "or a larger grid (for attack states prefer 4x2), otherwise the first crop can cut weapons/effects"
                )
        if args.split_mode == "components":
            cells = split_components(img, count)
        elif args.split_mode == "overlap":
            cells = split_cells_overlap(img, count, args.cols, args.rows, args.overlap_x, args.overlap_y)
        elif args.split_mode == "overlap-clean":
            cells = split_cells_overlap_clean(
                img,
                count,
                args.cols,
                args.rows,
                args.overlap_x,
                args.overlap_y,
                args.neighbor_pad,
            )
        elif args.split_mode == "bodyaware":
            cells = split_cells_bodyaware(
                img,
                count,
                args.cols,
                args.rows,
                args.overlap_x,
                args.overlap_y,
                args.neighbor_pad,
            )
        else:
            cells = split_cells(img, count, args.cols, args.rows)
    source = Image.open(args.source).convert("RGBA") if args.source else None
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    mode_coerced = args.fixed_canvas and args.mode != "standard"
    used_scale: float | None = None
    if args.fixed_canvas:
        records, used_scale = process_standard(
            cells,
            source,
            out_dir,
            name_prefix,
            args.state,
            canvas_size,
            min_margin,
            fixed_canvas=True,
            fixed_scale=args.scale,
        )
    elif args.mode == "attack-overflow":
        records = process_attack_overflow(
            cells,
            source,
            out_dir,
            name_prefix,
            args.state,
            canvas_size,
            min_margin,
            args.attack_min_width,
        )
    elif args.mode == "fixed-scale-overflow":
        records = process_fixed_scale_overflow(
            cells,
            source,
            out_dir,
            name_prefix,
            args.state,
            canvas_size,
            min_margin,
            args.attack_min_width,
        )
    else:
        records, used_scale = process_standard(
            cells,
            source,
            out_dir,
            name_prefix,
            args.state,
            canvas_size,
            min_margin,
        )

    frame_paths = [out_dir / f"{name_prefix}_{args.state}_{i}.png" for i in range(count)]
    preview_path = Path(args.preview)
    validation_path = Path(args.validation)
    make_preview(frame_paths, preview_path, args.state)
    write_validation(records, validation_path)
    if args.json:
        write_json_result(
            Path(args.json),
            records,
            out_dir,
            name_prefix,
            args.state,
            args.mode,
            key_color,
            preview_path,
            validation_path,
            count,
            canvas_size,
            min_margin,
            mode_coerced,
            used_scale,
        )

    print(f"state={args.state} mode={args.mode} frames={len(frame_paths)}")
    print(f"preview={args.preview}")
    print(f"validation={args.validation}")
    failures = [record for record in records if str(record.get("passed")) != "True"]
    if failures:
        print(f"failures={len(failures)}")
        for record in failures:
            print(record)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
