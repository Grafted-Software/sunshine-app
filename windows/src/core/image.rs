//! Pure image helpers for the capture pipeline: which GPU mip level to read back, rotation, and the tray icon.

/// Long edge of the per-tick readback that the dHash gate and the photo-region finder look at. Regions are then read
/// again at the detail their model needs (`Capture::read_region`).
pub const MODEL_MAX_EDGE: u32 = 1024;
/// OCR needs near-native text size: desktop text is ~12–16 px tall at 100% scaling, so don't go below this.
pub const OCR_MIN_EDGE: u32 = 1500;

/// D3D mip size: halve and floor, never below 1.
pub fn mip_size(size: u32, level: u32) -> u32 {
    (size >> level).max(1)
}

/// Mip levels to allocate: down to the first level whose long edge is ≤ 512.
pub fn mip_count(width: u32, height: u32) -> u32 {
    let long = width.max(height);
    let mut n = 1;
    while mip_size(long, n - 1) > 512 {
        n += 1;
    }
    n
}

/// The largest level whose long edge is ≤ `MODEL_MAX_EDGE` (level 0 when the output is already that small).
pub fn model_level(width: u32, height: u32) -> u32 {
    let long = width.max(height);
    (0..mip_count(width, height)).find(|&l| mip_size(long, l) <= MODEL_MAX_EDGE).unwrap_or(mip_count(width, height) - 1)
}

/// The smallest level that still has `OCR_MIN_EDGE` on the long edge, without exceeding the OCR engine's limit.
pub fn ocr_level(width: u32, height: u32, max_dimension: u32) -> u32 {
    let long = width.max(height);
    let mut level = 0;
    while level + 1 < mip_count(width, height) && mip_size(long, level + 1) >= OCR_MIN_EDGE {
        level += 1;
    }
    while mip_size(long, level) > max_dimension && level + 1 < mip_count(width, height) {
        level += 1;
    }
    level
}

/// DXGI_MODE_ROTATION values (Desktop Duplication hands out the unrotated surface).
pub const ROTATE90: i32 = 2;
pub const ROTATE180: i32 = 3;
pub const ROTATE270: i32 = 4;

/// Turns a duplicated surface the way the monitor shows it: `rotation` degrees clockwise (90/180/270 for DXGI's
/// ROTATE90/180/270). Returns the pixels (tightly packed BGRA) and the new width and height.
pub fn rotate_bgra(src: &[u8], w: u32, h: u32, rotation: i32) -> (Vec<u8>, u32, u32) {
    let (w, h) = (w as usize, h as usize);
    let (nw, nh) = if matches!(rotation, ROTATE90 | ROTATE270) { (h, w) } else { (w, h) };
    if !matches!(rotation, ROTATE90 | ROTATE180 | ROTATE270) {
        return (src.to_vec(), w as u32, h as u32);
    }
    let mut out = vec![0u8; src.len()];
    for y in 0..h {
        for x in 0..w {
            let (dx, dy) = match rotation {
                ROTATE90 => (h - 1 - y, x),
                ROTATE180 => (w - 1 - x, h - 1 - y),
                _ => (y, w - 1 - x),
            };
            out[(dy * nw + dx) * 4..][..4].copy_from_slice(&src[(y * w + x) * 4..][..4]);
        }
    }
    (out, nw as u32, nh as u32)
}

/// The tray and window icon, drawn in code so there's no resource step: a sun disc with eight rays, RGBA.
pub fn sun_icon_rgba(size: u32, rgb: [u8; 3]) -> Vec<u8> {
    let c = size as f32 / 2.0;
    let (disc, ray_in, ray_out, ray_w) =
        (size as f32 * 0.25, size as f32 * 0.34, size as f32 * 0.48, size as f32 * 0.06);
    let mut out = vec![0u8; (size * size * 4) as usize];
    for y in 0..size {
        for x in 0..size {
            // 4x4 supersampling for smooth edges at 16–32 px.
            let mut hit = 0;
            for sy in 0..4 {
                for sx in 0..4 {
                    let dx = x as f32 + (sx as f32 + 0.5) / 4.0 - c;
                    let dy = y as f32 + (sy as f32 + 0.5) / 4.0 - c;
                    let r = (dx * dx + dy * dy).sqrt();
                    let on_ray = (0..8).any(|k| {
                        let a = k as f32 * std::f32::consts::FRAC_PI_4;
                        let along = dx * a.cos() + dy * a.sin();
                        let across = (-dx * a.sin() + dy * a.cos()).abs();
                        along >= ray_in && along <= ray_out && across <= ray_w
                    });
                    hit += (r <= disc || on_ray) as u32;
                }
            }
            let i = ((y * size + x) * 4) as usize;
            out[i..i + 4].copy_from_slice(&[rgb[0], rgb[1], rgb[2], (hit * 255 / 16) as u8]);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels() {
        assert_eq!(mip_count(1920, 1080), 3); // 1920, 960, 480
        assert_eq!(model_level(1920, 1080), 1);
        assert_eq!(ocr_level(1920, 1080, 10_000), 0);
        assert_eq!(model_level(3840, 2160), 2);
        assert_eq!(ocr_level(3840, 2160, 10_000), 1); // 1920
        assert_eq!(ocr_level(3840, 2160, 1000), 2); // capped by the engine
        assert_eq!(model_level(800, 600), 0);
        assert_eq!(mip_count(800, 600), 2);
    }

    #[test]
    fn rotates_clockwise() {
        // 2x1: A B  →  90° clockwise is 1x2: A over B.
        let src = [1, 1, 1, 1, 2, 2, 2, 2];
        assert_eq!(rotate_bgra(&src, 2, 1, ROTATE90), (vec![1, 1, 1, 1, 2, 2, 2, 2], 1, 2));
        assert_eq!(rotate_bgra(&src, 2, 1, ROTATE270), (vec![2, 2, 2, 2, 1, 1, 1, 1], 1, 2));
        assert_eq!(rotate_bgra(&src, 2, 1, ROTATE180), (vec![2, 2, 2, 2, 1, 1, 1, 1], 2, 1));
        assert_eq!(rotate_bgra(&src, 2, 1, 1).1, 2);
    }

    #[test]
    fn icon_has_solid_center_and_clear_corner() {
        let icon = sun_icon_rgba(32, [232, 163, 61]);
        assert_eq!(&icon[(16 * 32 + 16) * 4..][..4], &[232, 163, 61, 255]);
        assert_eq!(icon[3], 0);
    }
}
