//! 64-bit difference hash used to skip classification of unchanged screens (port of `FrameHash.swift`).

/// Same gate as iOS: a frame within this Hamming distance of the last analyzed one is treated as unchanged.
pub const UNCHANGED_DISTANCE: u32 = 4;

/// The frame drawn as 9x8 grayscale (box filter), one bit per horizontal neighbour pair (left brighter than right).
/// `bgra` is 4 bytes per pixel with `stride` bytes per row.
pub fn dhash_bgra(bgra: &[u8], width: usize, height: usize, stride: usize) -> u64 {
    let mut cells = [[0u64; 9]; 8];
    let mut counts = [[0u64; 9]; 8];
    for y in 0..height {
        let cy = y * 8 / height;
        let row = &bgra[y * stride..y * stride + width * 4];
        for x in 0..width {
            let cx = x * 9 / width;
            let p = &row[x * 4..x * 4 + 4];
            // Rec. 601 luma in integer math: B, G, R order.
            cells[cy][cx] += (29 * p[0] as u64 + 150 * p[1] as u64 + 77 * p[2] as u64) >> 8;
            counts[cy][cx] += 1;
        }
    }
    let mut hash = 0u64;
    for y in 0..8 {
        for x in 0..8 {
            let a = cells[y][x] / counts[y][x].max(1);
            let b = cells[y][x + 1] / counts[y][x + 1].max(1);
            hash = (hash << 1) | (a > b) as u64;
        }
    }
    hash
}

pub fn distance(a: u64, b: u64) -> u32 {
    (a ^ b).count_ones()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gradient(w: usize, h: usize, flip: bool) -> Vec<u8> {
        let mut v = vec![0u8; w * h * 4];
        for y in 0..h {
            for x in 0..w {
                let g = (x * 255 / (w - 1)) as u8;
                let g = if flip { 255 - g } else { g };
                v[(y * w + x) * 4..][..4].copy_from_slice(&[g, g, g, 255]);
            }
        }
        v
    }

    #[test]
    fn gradients() {
        let (w, h) = (90, 40);
        assert_eq!(dhash_bgra(&gradient(w, h, false), w, h, w * 4), 0);
        assert_eq!(dhash_bgra(&gradient(w, h, true), w, h, w * 4), u64::MAX);
        assert_eq!(distance(0, u64::MAX), 64);
    }
}
